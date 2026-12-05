import AppKit
import Defaults
import KeyboardShortcuts

/// Pure, testable descriptor for the native `NSStatusItem` left-click menu structure
/// (strictly 3 groups, 9 top-level clickable items, shortcut hints, and 6pt clipboard status dot).
enum StatusBarMenuSpec {
    static let dotDiameter: CGFloat = 6
    static let dotOffHex = "#94A3B8"
    static let dotOnHex = "#059669"

    static let dotOffColor = NSColor(
        red: 0x94 / 255.0,
        green: 0xA3 / 255.0,
        blue: 0xB8 / 255.0,
        alpha: 1.0
    )
    static let dotOnColor = NSColor(
        red: 0x05 / 255.0,
        green: 0x96 / 255.0,
        blue: 0x69 / 255.0,
        alpha: 1.0
    )

    static func dotHex(isEnabled: Bool) -> String {
        isEnabled ? dotOnHex : dotOffHex
    }

    static func statusDotImage(isEnabled: Bool) -> NSImage {
        let canvasSize = NSSize(width: 14, height: 14)
        let color = isEnabled ? dotOnColor : dotOffColor
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            let dotRect = NSRect(
                x: (rect.width - dotDiameter) / 2,
                y: (rect.height - dotDiameter) / 2,
                width: dotDiameter,
                height: dotDiameter
            )
            color.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Maps a `KeyboardShortcuts.Shortcut` to `(keyEquivalent, modifierMask)` for `NSMenuItem`.
    static func menuShortcut(for name: KeyboardShortcuts.Name) -> (keyEquivalent: String, modifiers: NSEvent.ModifierFlags)? {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: name),
              let keyChar = keyEquivalentCharacter(for: shortcut.key)
        else { return nil }
        return (keyChar, shortcut.modifiers)
    }

    private static func keyEquivalentCharacter(for key: KeyboardShortcuts.Key?) -> String? {
        guard let key else { return nil }
        switch key {
        case .a: return "a"
        case .b: return "b"
        case .c: return "c"
        case .d: return "d"
        case .e: return "e"
        case .f: return "f"
        case .g: return "g"
        case .h: return "h"
        case .i: return "i"
        case .j: return "j"
        case .k: return "k"
        case .l: return "l"
        case .m: return "m"
        case .n: return "n"
        case .o: return "o"
        case .p: return "p"
        case .q: return "q"
        case .r: return "r"
        case .s: return "s"
        case .t: return "t"
        case .u: return "u"
        case .v: return "v"
        case .w: return "w"
        case .x: return "x"
        case .y: return "y"
        case .z: return "z"
        case .zero: return "0"
        case .one: return "1"
        case .two: return "2"
        case .three: return "3"
        case .four: return "4"
        case .five: return "5"
        case .six: return "6"
        case .seven: return "7"
        case .eight: return "8"
        case .nine: return "9"
        default: return nil
        }
    }
}

/// Native macOS `NSStatusItem` controller replacing SwiftUI `MenuBarExtra`.
/// - Left-click opens a strictly 3-group, 9-item Aqua light menu with shortcut hints and
///   a 6pt clipboard-monitor status dot (`#94A3B8` off / `#059669` on).
/// - Right-click dispatches immediately with zero menu flash to `openSettings` (default) or `openLookup`.
/// - Automatically syncs custom menu bar icon preferences (`menuBarIconStyle` / `menuBarCustomIcon*`).
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    struct Actions {
        var onScreenshotOCR: @MainActor () -> Void
        var onSilentOCR: @MainActor () -> Void
        var onOpenLookup: @MainActor () -> Void
        var onTranslateClipboardOnce: @MainActor () -> Void
        var onToggleClipboardMonitor: @MainActor () -> Void
        var onOpenHistory: @MainActor () -> Void
        var onOpenAbout: @MainActor () -> Void = {}
        var onOpenSettings: @MainActor () -> Void
        var onQuit: @MainActor () -> Void
    }

    private var statusItem: NSStatusItem?
    private let actions: Actions
    private let isClipboardMonitorEnabled: @MainActor () -> Bool
    private let rightClickActionProvider: @MainActor () -> MenuBarRightClickAction
    private var iconObservationTask: Task<Void, Never>?

    init(
        installStatusItem: Bool = true,
        isClipboardMonitorEnabled: @escaping @MainActor () -> Bool = { Defaults[.clipboardMonitorEnabled] },
        rightClickActionProvider: @escaping @MainActor () -> MenuBarRightClickAction = { Defaults[.menuBarRightClickAction] },
        actions: Actions
    ) {
        self.actions = actions
        self.isClipboardMonitorEnabled = isClipboardMonitorEnabled
        self.rightClickActionProvider = rightClickActionProvider
        super.init()

        if installStatusItem {
            setupStatusItem()
            observeIconChanges()
        }
    }

    deinit {
        iconObservationTask?.cancel()
    }

    func tearDown() {
        iconObservationTask?.cancel()
        iconObservationTask = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    // MARK: - Status Item Setup & Icon Sync

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            // Keep button.appearance = nil so template icons automatically adapt to
            // macOS light/dark menu bar and wallpaper vibrancy (while the dropdown menu stays Aqua).
            button.appearance = nil
            button.target = self
            button.action = #selector(handleStatusItemButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = AppIdentity.displayName
        }
        statusItem = item
        refreshStatusBarIcon()
    }

    private func observeIconChanges() {
        iconObservationTask?.cancel()
        iconObservationTask = Task { @MainActor [weak self] in
            for await _ in Defaults.updates(
                .menuBarIconStyle,
                .menuBarCustomIconSource,
                .menuBarCustomSymbolName,
                .menuBarCustomIconIsTemplate,
                .menuBarCustomIconRevision
            ) {
                guard !Task.isCancelled else { break }
                self?.refreshStatusBarIcon()
            }
        }
    }

    func refreshStatusBarIcon() {
        guard let button = statusItem?.button else { return }
        button.appearance = nil
        button.image = Self.resolveStatusBarImage()
    }

    /// Exposed for unit tests to verify status item button appearance inheritance.
    var testingStatusButtonAppearance: NSAppearance? {
        statusItem?.button?.appearance
    }

    static func resolveStatusBarImage(
        style: MenuBarIconStyle = Defaults[.menuBarIconStyle],
        customSource: MenuBarCustomIconSource = Defaults[.menuBarCustomIconSource],
        customSymbolName: String = Defaults[.menuBarCustomSymbolName],
        customIconIsTemplate: Bool = Defaults[.menuBarCustomIconIsTemplate]
    ) -> NSImage? {
        switch style {
        case .filled:
            return makeBrandTemplateImage() ?? symbolImage(named: MenuBarIconCatalog.defaultSymbol)
        case .custom:
            switch customSource {
            case .symbol:
                if let custom = symbolImage(named: customSymbolName) {
                    return custom
                }
                return makeBrandTemplateImage() ?? symbolImage(named: MenuBarIconCatalog.defaultSymbol)
            case .image:
                if let customImage = MenuBarIconStore.loadCustomIcon(isTemplate: customIconIsTemplate) {
                    return customImage
                }
                return makeBrandTemplateImage() ?? symbolImage(named: MenuBarIconCatalog.defaultSymbol)
            }
        }
    }

    /// Draws the minimalist geometric speech-bubble + optical peek iris brand mark as an 18×18pt
    /// macOS template image (`isTemplate = true`) so it adapts cleanly to light and dark menu bars.
    static func makeBrandTemplateImage(size: CGSize = CGSize(width: 18, height: 18)) -> NSImage? {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let w = rect.width
            let h = rect.height
            let cx = w * 0.50
            let cy = h * 0.54

            let bubbleW = w * 0.84
            let bubbleH = h * 0.66
            let bx = cx - bubbleW / 2
            let by = cy - bubbleH / 2
            let r = w * 0.21

            let bubble = CGMutablePath()
            bubble.move(to: CGPoint(x: bx + r, y: by + bubbleH))
            bubble.addLine(to: CGPoint(x: bx + bubbleW - r, y: by + bubbleH))
            bubble.addArc(tangent1End: CGPoint(x: bx + bubbleW, y: by + bubbleH),
                          tangent2End: CGPoint(x: bx + bubbleW, y: by + bubbleH - r), radius: r)
            bubble.addLine(to: CGPoint(x: bx + bubbleW, y: by + r))
            bubble.addArc(tangent1End: CGPoint(x: bx + bubbleW, y: by),
                          tangent2End: CGPoint(x: bx + bubbleW - r, y: by), radius: r)

            let tailRight = bx + bubbleW * 0.36
            let tailTip = CGPoint(x: bx + bubbleW * 0.14, y: by - h * 0.13)
            let tailLeft = bx + bubbleW * 0.18
            bubble.addLine(to: CGPoint(x: tailRight, y: by))
            bubble.addQuadCurve(to: tailTip, control: CGPoint(x: tailRight - w * 0.09, y: by - h * 0.04))
            bubble.addQuadCurve(to: CGPoint(x: tailLeft, y: by + h * 0.05), control: CGPoint(x: tailTip.x - w * 0.02, y: tailTip.y + h * 0.04))
            bubble.addCurve(to: CGPoint(x: bx, y: by + r),
                            control1: CGPoint(x: bx + w * 0.04, y: by + h * 0.08),
                            control2: CGPoint(x: bx, y: by + r * 0.55))
            bubble.addLine(to: CGPoint(x: bx, y: by + bubbleH - r))
            bubble.addArc(tangent1End: CGPoint(x: bx, y: by + bubbleH),
                          tangent2End: CGPoint(x: bx + r, y: by + bubbleH), radius: r)
            bubble.closeSubpath()

            // Eye cutout
            let eyeHalfW = w * 0.27
            let eyeCtrlY = h * 0.24
            let eye = CGMutablePath()
            eye.move(to: CGPoint(x: cx - eyeHalfW, y: cy))
            eye.addQuadCurve(to: CGPoint(x: cx + eyeHalfW, y: cy), control: CGPoint(x: cx, y: cy + eyeCtrlY))
            eye.addQuadCurve(to: CGPoint(x: cx - eyeHalfW, y: cy), control: CGPoint(x: cx, y: cy - eyeCtrlY))
            eye.closeSubpath()

            // Solid pupil dot centered inside eye cutout
            let pupilR = w * 0.088
            let pupil = CGPath(ellipseIn: CGRect(x: cx - pupilR, y: cy - pupilR, width: pupilR * 2, height: pupilR * 2), transform: nil)

            let combined = CGMutablePath()
            combined.addPath(bubble)
            combined.addPath(eye)
            combined.addPath(pupil)

            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(combined)
            ctx.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppIdentity.displayName
        return image
    }

    private static func symbolImage(named name: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: AppIdentity.displayName) else {
            return nil
        }
        img.isTemplate = true
        return img
    }

    // MARK: - Click Dispatch (Left Menu / Right Direct Action)

    @objc private func handleStatusItemButtonClick(_ sender: Any?) {
        let currentEvent = NSApp.currentEvent
        let isRightClick: Bool
        if let event = currentEvent {
            isRightClick = event.type == .rightMouseUp
                || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))
        } else {
            isRightClick = false
        }
        handleClick(isRightClick: isRightClick)
    }

    /// Deterministic click entrypoint (directly unit-testable without status bar UI).
    /// Returns `true` if a right-click direct action executed (no menu shown),
    /// or `false` if left-click menu path was taken.
    @discardableResult
    func handleClick(isRightClick: Bool) -> Bool {
        if isRightClick {
            performRightClickAction()
            return true
        }
        presentLeftClickMenu()
        return false
    }

    /// Execute the configured right-click action immediately with zero menu flash.
    func performRightClickAction(_ overrideAction: MenuBarRightClickAction? = nil) {
        let action = overrideAction ?? rightClickActionProvider()
        switch action {
        case .openSettings:
            actions.onOpenSettings()
        case .openLookup:
            actions.onOpenLookup()
        }
    }

    private func presentLeftClickMenu() {
        guard let statusItem, let button = statusItem.button else { return }
        let menu = buildMenu()
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        let closedID = ObjectIdentifier(menu)
        MainActor.assumeIsolated {
            if let currentMenu = self.statusItem?.menu, ObjectIdentifier(currentMenu) == closedID {
                self.statusItem?.menu = nil
            }
        }
    }

    // MARK: - Left-Click Menu Construction (3 Groups, 9 Top-Level Items)

    func buildMenu() -> NSMenu {
        let menu = NSMenu(title: AppIdentity.displayName)
        menu.autoenablesItems = false

        // Group 1: 动作区 (5 items)
        let ocrItem = makeItem(
            title: String(localized: "截图 OCR"),
            action: #selector(triggerScreenshotOCR),
            shortcutName: .ocrScreenshot
        )
        let silentOCRItem = makeItem(
            title: String(localized: "静默 OCR"),
            action: #selector(triggerSilentOCR),
            shortcutName: .silentOCR
        )
        let lookupItem = makeItem(
            title: String(localized: "输入查词"),
            action: #selector(triggerOpenLookup),
            shortcutName: .inputTranslation
        )
        let clipboardOnceItem = makeItem(
            title: String(localized: "单次翻译剪贴板"),
            action: #selector(triggerTranslateClipboardOnce),
            shortcutName: .clipboardTranslation
        )

        let monitorEnabled = isClipboardMonitorEnabled()
        let monitorTitle = monitorEnabled
            ? String(localized: "监听剪贴板（已开启）")
            : String(localized: "监听剪贴板（已关闭）")
        let monitorItem = NSMenuItem(
            title: monitorTitle,
            action: #selector(triggerToggleClipboardMonitor),
            keyEquivalent: ""
        )
        monitorItem.target = self
        monitorItem.isEnabled = true
        monitorItem.image = StatusBarMenuSpec.statusDotImage(isEnabled: monitorEnabled)
        monitorItem.state = monitorEnabled ? .on : .off
        monitorItem.representedObject = StatusBarMenuSpec.dotHex(isEnabled: monitorEnabled)

        menu.addItem(ocrItem)
        menu.addItem(silentOCRItem)
        menu.addItem(lookupItem)
        menu.addItem(clipboardOnceItem)
        menu.addItem(monitorItem)

        // Divider 1
        menu.addItem(.separator())

        // Group 2: 回顾区 (1 item)
        let historyItem = NSMenuItem(
            title: String(localized: "最近历史"),
            action: #selector(triggerOpenHistory),
            keyEquivalent: ""
        )
        historyItem.target = self
        historyItem.isEnabled = true
        menu.addItem(historyItem)

        // Divider 2
        menu.addItem(.separator())

        // Group 3: 系统区 (3 items: 偏好设置… → 关于 → 退出 MoePeekPlus)
        let settingsItem = NSMenuItem(
            title: String(localized: "偏好设置…"),
            action: #selector(triggerOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        settingsItem.isEnabled = true
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(
            title: String(localized: "关于"),
            action: #selector(triggerOpenAbout),
            keyEquivalent: ""
        )
        aboutItem.target = self
        aboutItem.isEnabled = true
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(
            title: String(localized: "退出 MoePeekPlus"),
            action: #selector(triggerQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        quitItem.isEnabled = true
        menu.addItem(quitItem)

        return menu
    }

    private func makeItem(
        title: String,
        action: Selector,
        shortcutName: KeyboardShortcuts.Name
    ) -> NSMenuItem {
        let shortcut = StatusBarMenuSpec.menuShortcut(for: shortcutName)
        let item = NSMenuItem(
            title: title,
            action: action,
            keyEquivalent: shortcut?.keyEquivalent ?? ""
        )
        if let modifiers = shortcut?.modifiers {
            item.keyEquivalentModifierMask = modifiers
        }
        item.target = self
        item.isEnabled = true
        return item
    }

    // MARK: - Selectors

    @objc private func triggerScreenshotOCR() { actions.onScreenshotOCR() }
    @objc private func triggerSilentOCR() { actions.onSilentOCR() }
    @objc private func triggerOpenLookup() { actions.onOpenLookup() }
    @objc private func triggerTranslateClipboardOnce() { actions.onTranslateClipboardOnce() }
    @objc private func triggerToggleClipboardMonitor() { actions.onToggleClipboardMonitor() }
    @objc private func triggerOpenHistory() { actions.onOpenHistory() }
    @objc private func triggerOpenAbout() { actions.onOpenAbout() }
    @objc private func triggerOpenSettings() { actions.onOpenSettings() }
    @objc private func triggerQuit() { actions.onQuit() }
}
