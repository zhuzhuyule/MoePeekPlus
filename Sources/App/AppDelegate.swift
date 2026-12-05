import AppKit
import Defaults
import KeyboardShortcuts

/// Handles app lifecycle, permission checks, and global shortcut registration.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // registry must be available before applicationDidFinishLaunching because
    // SwiftUI evaluates MoePeekPlusApp.body (which reads registry) during app init.
    static let urlScheme = AppIdentity.urlScheme
    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    lazy var registry = TranslationProviderRegistry.builtIn()
    lazy var ttsRegistry = TTSProviderRegistry.builtIn()
    lazy var ttsCoordinator = TTSCoordinator(registry: ttsRegistry)
    var coordinator: TranslationCoordinator!
    var panelController: PopupPanelController!
    var permissionManager: PermissionManager!
    var onboardingController: OnboardingWindowController!
    var selectionMonitor: SelectionMonitor!
    var triggerIconController: TriggerIconController!
    lazy var copyToastController = CopyToastController()
    lazy var updaterController = UpdaterController()
    var settingsController: SettingsWindowController!
    var historyController: HistoryWindowController!
    var statusBarController: StatusBarController?
    var clipboardMonitorService: ClipboardMonitorService!
    private var clipboardMonitorObserverTask: Task<Void, Never>?
    private var smartTranslationTask: Task<Void, Never>?
    private var smartTranslationTaskID: UUID?

    func applicationDidFinishLaunching(_: Notification) {
        applyLanguageOverride()

        // Migrate old settings to new namespaced keys (one-time)
        migrateDefaults()

        permissionManager = PermissionManager()
        coordinator = TranslationCoordinator(
            permissionManager: permissionManager,
            registry: registry,
            ocrProvider: OCRServiceRouter(vlmProvider: VLMOCRProvider(registry: registry)),
            historyStore: ActionHistoryStore.shared
        )
        settingsController = SettingsWindowController(
            registry: registry,
            ttsRegistry: ttsRegistry,
            ttsCoordinator: ttsCoordinator,
            updaterController: updaterController
        )
        historyController = HistoryWindowController(
            store: ActionHistoryStore.shared,
            onReopenRecord: { [weak self] record in
                guard let self else { return }
                self.cancelSmartTranslation()
                self.coordinator.restoreFromHistory(record)
                self.panelController.showAtScreenCenter()
            },
            onShowToast: { [weak self] message in
                self?.copyToastController.show(message: message)
            },
            suppressWindowOrdering: Self.isRunningUnitTests
        )
        panelController = PopupPanelController(
            coordinator: coordinator,
            ttsCoordinator: ttsCoordinator,
            settingsController: settingsController,
            historyController: historyController,
            copyToastController: copyToastController
        )
        onboardingController = OnboardingWindowController(permissionManager: permissionManager, registry: registry)
        selectionMonitor = SelectionMonitor()
        triggerIconController = TriggerIconController()
        clipboardMonitorService = ClipboardMonitorService(
            autoStartPollingLoop: !Self.isRunningUnitTests,
            onTextCaptured: { [weak self] text in
                self?.handleCapturedClipboardText(text)
            }
        )
        // Keep unit-test runs headless without touching activation policy,
        // global shortcuts, status bar, host clipboard, or presenting onboarding windows.
        guard !Self.isRunningUnitTests else { return }

        // Background silent local CLI binary + `--version` discovery (never blocks MainActor,
        // never launches Tier 1 ACP sessions on startup).
        ACPDiscoveryCoordinator.shared.triggerBackgroundDiscoveryIfNeeded()

        // Non-blocking once-per-day background exchange rate refresh (never blocks startup or detection).
        ExchangeRateStore.shared.triggerBackgroundRefreshIfNeeded()

        // Anonymous install-scale ping (random per-install UUID, no hardware identifiers):
        // at most once per 20h, independent of the update-check toggle, silent on failure.
        TelemetryController.shared.pingIfDue()

        ClipboardWriteCoordinator.register(clipboardMonitorService)
        setupMainMenu()
        setupStatusBar()
        setupClipboardMonitor()

        // Apply dock visibility — always set explicitly because macOS may cache
        // .regular from a previous session, ignoring LSUIElement on relaunch.
        NSApp.setActivationPolicy(Defaults[.showInDock] ? .regular : .accessory)

        setupShortcuts()
        setupSelectionMonitor()

        // Show onboarding on first launch; returning users start silently as a menu bar app.
        if !Defaults[.hasCompletedOnboarding] {
            // Delay to let SwiftUI finish scene setup; async alone is insufficient.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.onboardingController.showWindow()
            }
        } else if !permissionManager.allPermissionsGranted {
            // Permissions lost after update — show a simplified recovery prompt.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.onboardingController.showPermissionRecovery()
            }
        }
        if !permissionManager.allPermissionsGranted {
            permissionManager.startPolling()
        }
    }

    // MARK: - URL Scheme Handler

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            _ = handleIncomingURL(url)
        }
    }

    /// Pure-entrypoint URL dispatcher supporting:
    /// 1. Official one-click config staging: `moepeekplus://configure?endpoint=...&token=...` (opens About tab for explicit user confirmation — never overwrites silently)
    /// 2. Primary lookup route: `moepeekplus://lookup?q=<text>&mode=<lookup|translate|explain|ask>`
    /// 3. Direct translate route: `moepeekplus://translate?text=<text>` (and legacy `mopeekplus://translate?text=<text>`)
    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        if let officialLink = OfficialConfigProvisioner.parseDeepLink(url) {
            OfficialConfigProvisioner.shared.stageIncomingDeepLink(officialLink)
            Defaults[.selectedSettingsTab] = .about
            settingsController.showWindow()
            return true
        }

        if let lookupRequest = LookupURLRouter.route(url) {
            openLookupPopup(initialQuery: lookupRequest.query, mode: lookupRequest.mode)
            return true
        }

        guard let text = LookupURLRouter.routeTranslate(url) else {
            return false
        }

        cancelSmartTranslation()
        coordinator.translate(text)
        if case .idle = coordinator.phase { return false }
        panelController.showAtCursor()
        return true
    }

    // MARK: - Lookup, Status Bar & Clipboard Monitor Wiring

    func openLookupPopup(initialQuery: String? = nil, mode: LookupMode = .lookup) {
        cancelSmartTranslation()
        coordinator.prepareLookupMode(initialQuery: initialQuery, mode: mode)
        panelController.showLookupAtScreenCenter()
    }

    func toggleClipboardMonitor() {
        let nextValue = !Defaults[.clipboardMonitorEnabled]
        Defaults[.clipboardMonitorEnabled] = nextValue
        clipboardMonitorService?.setEnabled(nextValue)
    }

    func handleCapturedClipboardText(_ text: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.cancelSmartTranslationAndWait()
            await self.coordinator.triggerSmartSelection(text)
            if case .idle = self.coordinator.phase { return }
            self.panelController.showAtCursor()
        }
    }

    private func setupStatusBar() {
        statusBarController = StatusBarController(
            installStatusItem: true,
            actions: StatusBarController.Actions(
                onScreenshotOCR: { [weak self] in
                    self?.performPureOCR()
                },
                onSilentOCR: { [weak self] in
                    self?.performSilentOCR()
                },
                onOpenLookup: { [weak self] in
                    self?.openLookupPopup()
                },
                onTranslateClipboardOnce: { [weak self] in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.cancelSmartTranslationAndWait()
                        await self.coordinator.translateClipboard()
                        self.panelController.showAtCursor()
                    }
                },
                onToggleClipboardMonitor: { [weak self] in
                    self?.toggleClipboardMonitor()
                },
                onOpenHistory: { [weak self] in
                    self?.historyController.showWindow()
                },
                onOpenAbout: { [weak self] in
                    self?.settingsController.showWindow(selecting: .about)
                },
                onOpenSettings: { [weak self] in
                    self?.settingsController.showWindow()
                },
                onQuit: {
                    NSApplication.shared.terminate(nil)
                }
            )
        )
    }

    private func setupClipboardMonitor() {
        clipboardMonitorService.setEnabled(Defaults[.clipboardMonitorEnabled])
        clipboardMonitorObserverTask?.cancel()
        clipboardMonitorObserverTask = Task { @MainActor [weak self] in
            for await enabled in Defaults.updates(.clipboardMonitorEnabled) {
                guard !Task.isCancelled else { break }
                self?.clipboardMonitorService?.setEnabled(enabled)
            }
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu (⌘, Settings → About → ⌘Q Quit)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: AppIdentity.displayName)
        let settingsItem = NSMenuItem(
            title: String(localized: "偏好设置…"),
            action: #selector(openSettingsFromMainMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        let aboutItem = NSMenuItem(
            title: String(localized: "关于"),
            action: #selector(openAboutFromMainMenu),
            keyEquivalent: ""
        )
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: String(localized: "退出 MoePeekPlus"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Standard Edit menu so ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z work in all TextFields & NSTextViews
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openAboutFromMainMenu() {
        settingsController.showWindow(selecting: .about)
    }

    @objc private func openSettingsFromMainMenu() {
        settingsController.showWindow()
    }

    // MARK: - Language Override

    private func applyLanguageOverride() {
        let language = Defaults[.appLanguage]
        if language == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    // MARK: - Migration

    private func migrateDefaults() {
        migrateV1ProviderSettings()
        migrateV3RemovedProviders()
        migrateV4PopupPositionKeys()
        migrateV5DefaultsSecretsToKeychain()
        TranslationProviderRegistry.migrateBilibiliDefaultVisionIfNeeded()
    }

    /// V4: Earlier builds of the remember-position feature stored the panel's bottom-left
    /// origin under `popupLastOriginX/Y`. We now persist the top-left corner under
    /// `popupLastTopLeftX/Y` so the visual position survives size changes. Convert any
    /// existing bottom-left value to top-left using the current default panel height as
    /// the best available approximation, then clear the legacy keys. If the saved flag is
    /// set but neither new nor old keys carry data, clear the flag so the panel falls back
    /// to cursor/center instead of opening at (0,0).
    private func migrateV4PopupPositionKeys() {
        let migrationKey = "hasMigratedPopupPositionToTopLeft"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        let ud = UserDefaults.standard
        let oldX = ud.object(forKey: "popupLastOriginX") as? Double
        let oldY = ud.object(forKey: "popupLastOriginY") as? Double

        if let oldX, let oldY {
            let height = Double(Defaults[.popupDefaultHeight])
            Defaults[.popupLastTopLeftX] = oldX
            Defaults[.popupLastTopLeftY] = oldY + height
            ud.removeObject(forKey: "popupLastOriginX")
            ud.removeObject(forKey: "popupLastOriginY")
        } else if Defaults[.popupHasSavedPosition],
                  Defaults[.popupLastTopLeftX] == 0,
                  Defaults[.popupLastTopLeftY] == 0 {
            Defaults[.popupHasSavedPosition] = false
        }

        UserDefaults.standard.set(true, forKey: migrationKey)
    }

    /// V1: Migrate old flat keys to namespaced provider keys.
    private func migrateV1ProviderSettings() {
        let migrationKey = "hasCompletedProviderMigration"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        // Migrate OpenAI settings to namespaced keys
        let oldBaseURL = Defaults.Key<String>("openAIBaseURL", default: "https://api.openai.com/v1")
        let oldModel = Defaults.Key<String>("openAIModel", default: "gpt-4o-mini")
        let oldPrompt = Defaults.Key<String>(
            "systemPromptTemplate",
            default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
        )

        let newBaseURL = Defaults.Key<String>("provider_openai_baseURL", default: "https://api.openai.com/v1")
        let newModel = Defaults.Key<String>("provider_openai_model", default: "gpt-4o-mini")
        let newPrompt = Defaults.Key<String>(
            "provider_openai_systemPrompt",
            default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
        )
        let newApiKey = Defaults.Key<String>("provider_openai_apiKey", default: "")

        // Only migrate if old keys have non-default values
        if UserDefaults.standard.object(forKey: "openAIBaseURL") != nil {
            Defaults[newBaseURL] = Defaults[oldBaseURL]
        }
        if UserDefaults.standard.object(forKey: "openAIModel") != nil {
            Defaults[newModel] = Defaults[oldModel]
        }
        if UserDefaults.standard.object(forKey: "systemPromptTemplate") != nil {
            Defaults[newPrompt] = Defaults[oldPrompt]
        }

        // Migrate Keychain API key directly to Defaults
        if let oldApiKey = KeychainHelper.load(key: "openai_api_key"), !oldApiKey.isEmpty {
            Defaults[newApiKey] = oldApiKey
        }

        // Migrate preferredService to enabledProviders
        if let preferred = UserDefaults.standard.string(forKey: "preferredService") {
            var enabled: Set<String> = []
            if preferred == "apple" {
                enabled = ["apple"]
            } else {
                enabled = ["openai"]
            }
            Defaults[.enabledProviders] = enabled
        }

        // Clean up old keys
        for oldKey in ["openAIBaseURL", "openAIModel", "systemPromptTemplate", "preferredService"] {
            UserDefaults.standard.removeObject(forKey: oldKey)
        }
        KeychainHelper.delete(key: "openai_api_key")

        UserDefaults.standard.set(true, forKey: migrationKey)
    }

    /// V5 (MED-01): Losslessly migrate legacy plaintext API keys & tokens from `UserDefaults` into Keychain.
    private func migrateV5DefaultsSecretsToKeychain() {
        let customIDs = Defaults[.customProviders].map(\.id)
        KeychainSecretStore.shared.migrateAllKnownLegacySecrets(customProviderIDs: customIDs)
    }

    /// V2: Migrate API keys from Keychain to Defaults for users who already completed V1 migration.
    private func migrateV2KeychainToDefaults() {
        let migrationKey = "hasCompletedKeychainToDefaultsMigration"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        let keychainKey = "provider.openai.apiKey"
        let defaultsKey = Defaults.Key<String>("provider_openai_apiKey", default: "")

        if let apiKey = KeychainHelper.load(key: keychainKey), !apiKey.isEmpty {
            Defaults[defaultsKey] = apiKey
            KeychainHelper.delete(key: keychainKey)
        }

        UserDefaults.standard.set(true, forKey: migrationKey)
    }

    /// V3: Remove provider IDs that no longer exist; fall back to default if none remain.
    private func migrateV3RemovedProviders() {
        let removedIDs: Set<String> = ["groq", "github-models"]
        var enabled = Defaults[.enabledProviders]
        let needsMigration = !enabled.isDisjoint(with: removedIDs)
        if needsMigration {
            enabled.subtract(removedIDs)
            if enabled.isEmpty {
                enabled = ["google"]
            }
            Defaults[.enabledProviders] = enabled
        }

        // Clean up orphaned Defaults keys for removed providers
        let suffixes = ["baseURL", "model", "systemPrompt", "apiKey"]
        for id in removedIDs {
            for suffix in suffixes {
                UserDefaults.standard.removeObject(forKey: "provider_\(id)_\(suffix)")
            }
        }
    }

    // MARK: - Shortcuts

    func performSmartTranslation() {
        let previousTask = smartTranslationTask
        previousTask?.cancel()

        let taskID = UUID()
        smartTranslationTaskID = taskID
        smartTranslationTask = Task { @MainActor [weak self] in
            // ClipboardGrabber restores the pasteboard during cancellation cleanup, so the next
            // invocation must not capture its snapshot until that cleanup has fully completed.
            if let previousTask {
                await previousTask.value
            }

            guard let self else { return }
            defer {
                if self.smartTranslationTaskID == taskID {
                    self.smartTranslationTask = nil
                    self.smartTranslationTaskID = nil
                }
            }

            guard !Task.isCancelled else { return }
            let result = await self.coordinator.translateSmart()
            guard !Task.isCancelled else { return }
            switch result {
            case .selection, .clipboard:
                self.panelController.showAtCursor()
            case .manualInput:
                self.panelController.showAtScreenCenter()
            case .cancelled:
                break
            }
        }
    }

    func cancelSmartTranslation() {
        smartTranslationTask?.cancel()
    }

    /// Screenshot shortcut (`⌥S`): runs Smart Mode OCR routing when enabled, or Pure OCR when disabled.
    func performPureOCR(applySmartRouting: Bool = Defaults[.smartModeEnabled]) {
        cancelSmartTranslation()
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await self.coordinator.performSmartOCR(applySmartRouting: applySmartRouting) {
            case .presentPopup, .presentEmptyImageGuide, .failed:
                self.panelController.showAtCursor()
            case let .silentCopied(count):
                self.copyToastController.show(message: String(localized: "已复制 \(count) 字"))
            case .cancelled:
                break
            }
        }
    }

    /// Silent OCR: copy recognized text to the clipboard; confirm with a small toast.
    func performSilentOCR() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.cancelSmartTranslationAndWait()
            guard !Task.isCancelled else { return }
            switch await self.coordinator.ocrToClipboard() {
            case .copied:
                self.copyToastController.show(message: String(localized: "Copied"))
            case .failed:
                self.panelController.showAtCursor()
            case .cancelled:
                break
            }
        }
    }

    @discardableResult
    func cancelSmartTranslationAndWait() async -> Bool {
        await SmartTranslationTaskCleanup.cancelAndWait(smartTranslationTask)
    }

    private func setupShortcuts() {
        KeyboardShortcuts.onKeyUp(for: .smartTranslation) { [weak self] in
            self?.performSmartTranslation()
        }

        KeyboardShortcuts.onKeyUp(for: .translateSelection) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                let outcome = await self.coordinator.translateSelection()
                if outcome.shouldPresent {
                    self.panelController.showAtCursor()
                }
            }
        }

        KeyboardShortcuts.onKeyUp(for: .ocrScreenshot) { [weak self] in
            guard let self else { return }
            self.performPureOCR()
        }

        KeyboardShortcuts.onKeyUp(for: .silentOCR) { [weak self] in
            self?.performSilentOCR()
        }

        KeyboardShortcuts.onKeyUp(for: .inputTranslation) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.openLookupPopup()
            }
        }

        KeyboardShortcuts.onKeyUp(for: .clipboardTranslation) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                await self.coordinator.translateClipboard()
                self.panelController.showAtCursor()
            }
        }
    }

    // MARK: - Selection Monitor

    /// Pure exclusion predicate for local in-app mouse events so recursive selection never self-triggers
    /// on trigger overlays, copy toasts, resize drags, or non-text AppKit controls.
    static func shouldIgnoreLocalSelectionEvent(
        _ event: NSEvent,
        ownsTriggerWindow: (NSWindow) -> Bool
    ) -> Bool {
        shouldIgnoreLocalSelection(
            in: event.window,
            locationInWindow: event.locationInWindow,
            ownsTriggerWindow: ownsTriggerWindow
        )
    }

    static func shouldIgnoreLocalSelection(
        in window: NSWindow?,
        locationInWindow: NSPoint,
        ownsTriggerWindow: (NSWindow) -> Bool
    ) -> Bool {
        guard let window else { return true }
        if ownsTriggerWindow(window) || window is CopyToastPanel {
            return true
        }
        // Hard security barrier: never allow recursive in-app selection inside or while editing
        // any secure text input (`NSSecureTextField` / `NSSecureTextView` / SwiftUI `SecureField`).
        if SelectionMonitor.isSecureTextResponder(window.firstResponder) {
            return true
        }
        if let popupPanel = window as? PopupPanel {
            if popupPanel.isUserResizing {
                return true
            }
            let bounds = NSRect(origin: .zero, size: popupPanel.frame.size)
            if PopupPanelResizeGeometry.hitTest(
                pointInWindow: locationInWindow,
                bounds: bounds
            ) != nil {
                return true
            }
        }
        if let contentView = window.contentView {
            // NSView.hitTest(_:) takes coordinates in the receiver's superview coordinate system.
            // Using contentView.convert(_:from: nil) would double-flip Y when contentView.isFlipped == true.
            let pointInSuperview = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
            if let hitView = contentView.hitTest(pointInSuperview) {
                if SelectionMonitor.isSecureTextHierarchy(startingAt: hitView) {
                    return true
                }
                var current: NSView? = hitView
                while let view = current {
                    if view is NSButton
                        || view is NSSegmentedControl
                        || view is NSSlider
                        || view is NSPopUpButton
                        || view is NSScroller
                    {
                        return true
                    }
                    current = view.superview
                }
            }
        }
        return false
    }

    private func setupSelectionMonitor() {
        panelController.isAuxiliaryWindowAllowed = { [weak self] window in
            self?.triggerIconController.ownsWindow(window) ?? false
        }
        panelController.onSelectionMonitorSuppress = { [weak self] in
            self?.selectionMonitor.suppressBriefly()
        }

        selectionMonitor.shouldSkipClipboardAccess = { [weak self] in
            self?.smartTranslationTask != nil
        }

        selectionMonitor.shouldIgnoreLocalEvent = { [weak self] event in
            guard let self else { return true }
            return Self.shouldIgnoreLocalSelectionEvent(event) { window in
                self.triggerIconController.ownsWindow(window)
            }
        }

        selectionMonitor.onTextSelectedWithOrigin = { [weak self] text, point, isLocal in
            guard let self else { return }
            self.triggerIconController.show(
                text: text,
                near: point,
                context: .selection,
                isLocalSelection: isLocal
            )
        }

        selectionMonitor.onMouseDown = { [weak self] _ in
            guard let self, self.triggerIconController.isVisible else { return }
            self.triggerIconController.dismissSilently()
        }

        // Left-clicking collapsed trigger ball always executes direct translation (never rerouted by SmartIntentRouter).
        triggerIconController.onPrimaryClickRequested = { [weak self] text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                await self.coordinator.translateTriggeredSelection(
                    text,
                    allowRichClipboardCapture: !isLocal
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        // Right-click / long-press right-click Smart Mode entry routes explicitly via SmartIntentRouter.
        triggerIconController.onSmartModeRequested = { [weak self] text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                await self.coordinator.triggerSmartSelection(
                    text,
                    applySmartRouting: true,
                    allowRichClipboardCapture: !isLocal,
                    frontmostBundleIDOverride: isLocal ? AppIdentity.bundleIdentifier : nil
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onCopyAndDismissed = { [weak self] _ in
            self?.selectionMonitor.suppressBriefly()
            self?.copyToastController.show(message: String(localized: "已复制"))
        }

        triggerIconController.onSmartToast = { [weak self] message in
            self?.selectionMonitor.suppressBriefly()
            self?.copyToastController.show(message: message)
        }

        triggerIconController.onTargetedTranslationRequested = { [weak self] targetCode, text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                self.coordinator.triggerTargetedTranslation(
                    text: text,
                    targetLanguageCode: targetCode,
                    allowReplaceSelection: !isLocal
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onStyledExplainRequested = { [weak self] style, text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                self.coordinator.triggerStyledExplain(
                    text: text,
                    style: style,
                    allowReplaceSelection: !isLocal
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onCustomPromptRequested = { [weak self] title, instruction, text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                self.coordinator.triggerCustomPromptAction(
                    title: title,
                    instruction: instruction,
                    text: text,
                    allowReplaceSelection: !isLocal
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onTempEditorRequested = { [weak self] text in
            guard let self else { return }
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                self.coordinator.prepareTempEditorMode(initialText: text)
                self.panelController.showTempEditorAtCursor()
            }
        }

        triggerIconController.onCodecWorkbenchRequested = { [weak self] text, initialMode, isAutoDetected in
            guard let self else { return }
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                self.coordinator.prepareCodecWorkbenchMode(
                    initialText: text,
                    initialMode: initialMode,
                    isAutoDetected: isAutoDetected
                )
                self.panelController.showCodecWorkbenchAtCursor()
            }
        }

        triggerIconController.onActionRequested = { [weak self] slot, text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                if let pureOutcome = await self.coordinator.triggerCapsuleAction(
                    slot,
                    text: text,
                    allowRichClipboardCapture: !isLocal
                ) {
                    switch pureOutcome {
                    case .presentPopup, .presentEmptyImageGuide, .failed:
                        self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
                    case let .silentCopied(count):
                        self.copyToastController.show(message: String(localized: "已复制 \(count) 字"))
                    case .cancelled:
                        break
                    }
                    return
                }
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onTranslateRequested = { [weak self] text in
            guard let self else { return }
            let isLocal = self.triggerIconController.lastTriggeredSelectionWasLocal
            self.selectionMonitor.suppressBriefly()
            Task { @MainActor in
                await self.cancelSmartTranslationAndWait()
                await self.coordinator.translateTriggeredSelection(
                    text,
                    allowRichClipboardCapture: !isLocal
                )
                if case .idle = self.coordinator.phase { return }
                self.panelController.showAtCursor(preservePositionIfVisible: isLocal)
            }
        }

        triggerIconController.onDismissed = { [weak self] in
            self?.selectionMonitor.suppressBriefly()
        }

        panelController.onDismiss = { [weak self] in
            self?.selectionMonitor.suppressBriefly()
            if self?.triggerIconController.isVisible == true {
                self?.triggerIconController.dismiss()
            }
        }

        selectionMonitor.start()
    }
}
