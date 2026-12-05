import AppKit
import Defaults
import Foundation
import SwiftUI

/// Central state manager for the translation & multi-action popup lifecycle.
@MainActor @Observable
final class TranslationCoordinator {
    /// Result of an interactive trigger: either show the popup or leave the current state untouched.
    enum ActionOutcome: Sendable {
        case present
        case preserve

        var shouldPresent: Bool {
            if case .present = self { return true }
            return false
        }
    }

    enum Phase: Equatable {
        case idle
        case active
    }

    enum ProviderState: Equatable {
        case awaitingUser
        case waiting
        case translating
        case streaming(partial: String)
        case completed(text: String)
        case error(message: String)
    }

    enum ActionStreamState: Equatable, Sendable {
        case idle
        case loading
        case streaming(partial: String)
        case completed(text: String)
        case error(message: String)

        var copyableText: String? {
            switch self {
            case let .streaming(partial):
                partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : partial
            case let .completed(text):
                text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            case .idle, .loading, .error:
                nil
            }
        }

        var isStreaming: Bool {
            switch self {
            case .loading, .streaming: true
            case .idle, .completed, .error: false
            }
        }
    }

    struct AskTurn: Identifiable, Equatable, Sendable {
        let id: UUID
        let question: String
        var answer: ActionStreamState

        init(id: UUID = UUID(), question: String, answer: ActionStreamState = .loading) {
            self.id = id
            self.question = question
            self.answer = answer
        }
    }

    enum AskInputMode: String, Equatable, Sendable {
        case ocrToLLM
        case vlmDirect
    }

    struct VisionGuardState: Equatable, Sendable {
        let currentProviderName: String
        let currentModelID: String
        let availableVisionProviders: [VisionCapabilityChecker.VisionProviderCandidate]
        let hasOCRText: Bool
    }

    /// Outcome of a Pure OCR flow (`⌥S` or capsule `纯OCR`).
    enum PureOCROutcome: Sendable, Equatable {
        case presentPopup
        case presentEmptyImageGuide
        case silentCopied(characterCount: Int)
        case cancelled
        case failed
    }

    // MARK: - Core Translate State

    private(set) var phase: Phase = .idle
    private(set) var sourceText: String = "" {
        didSet {
            if sourceText != oldValue {
                sourceMetrics = LocalTextMetrics.analyze(sourceText)
            }
        }
    }
    /// Cached zero-latency text & token statistics for `sourceText`, recomputed only when `sourceText` changes.
    private(set) var sourceMetrics: LocalTextMetrics = LocalTextMetrics.analyze("")
    private(set) var sourceAttachments: [String: SourceImageAttachment] = [:]
    private(set) var detectedLanguage: String?
    private(set) var targetLanguage: String = ""
    private(set) var providerStates: [String: ProviderState] = [:]
    private(set) var globalError: String?
    private(set) var detectionResult: DetectionResult?
    /// Expanded provider slots for the current translation session (preserves display order).
    private(set) var activeSlots: [any TranslationProvider] = []
    /// Incremented on each new translation so views can reset transient UI state (e.g. expanded cards).
    private(set) var translationGeneration: Int = 0
    /// Provider currently showing transient copy confirmation feedback.
    private(set) var copiedProviderID: String?
    /// Incremented on every copy confirmation so repeated copies retrigger visual feedback.
    private(set) var copyFeedbackGeneration: Int = 0
    /// When true, clicking outside the popup will not dismiss it (reset on every dismiss).
    var isPinned: Bool = false

    // MARK: - Phase 1 Multi-Action / OCR / VLM State

    private(set) var activeAction: PopupActionSlot = .translate
    var isSourceCollapsed: Bool = false

    /// In-memory compressed screenshot (long edge <= 2048px JPEG). Released unconditionally on dismiss,
    /// silent copy completion, or any non-screenshot trigger.
    private(set) var capturedScreenshot: CapturedScreenshot?
    private(set) var ocrResult: OCRResult?
    /// Complete OCR text preserved across partial selection handoffs in the same screenshot session.
    private(set) var fullOCRText: String = ""
    /// Current selection inside the Pure OCR editable text view (used for `⌘C`, live micro-data refresh, and handoff).
    var pureOCRSelectedText: String = "" {
        didSet {
            guard pureOCRSelectedText != oldValue else { return }
            refreshPureOCRMicroData()
        }
    }

    /// Text displayed and edited inside `PureOCRView` (keeps complete OCR text even after partial handoff).
    var pureOCRDisplayText: String {
        !fullOCRText.isEmpty ? fullOCRText : sourceText
    }

    private(set) var explainState: ActionStreamState = .idle
    private(set) var explainModelName: String = ""
    private(set) var explainPrivacyBadgeKind: PrivacyBadgeKind = .cloudLLM

    private(set) var askInputMode: AskInputMode = .ocrToLLM
    private(set) var askSummaryState: ActionStreamState = .idle
    private(set) var askTurns: [AskTurn] = []
    private(set) var askModelName: String = ""
    private(set) var askPrivacyBadgeKind: PrivacyBadgeKind = .cloudLLM
    private(set) var askProviderOverrideID: String?
    private(set) var visionGuardState: VisionGuardState?

    private(set) var sessionCache = SessionResultCache()

    // MARK: - Phase 1.5 Smart Intent & Local Micro-Data State

    private(set) var smartDecision: SmartIntentDecision?
    private(set) var activePromptStyle: SmartPromptStyle = .kiss
    /// Active explanation lens IDs (1 = single perspective, 2...3 = multi-select combined explanation).
    private(set) var selectedExplainLensIDs: [String] = [BuiltInExplainLens.kiss.id]
    /// Non-nil when displaying a Screenshot / OCR special post-processing action inside the Explain card.
    private(set) var activeOCRAction: OCRSpecialAction?
    private(set) var microDataItems: [LocalMicroDataItem] = []
    private(set) var detectedBarcodes: [DetectedBarcodeItem] = []
    /// True ONLY when the active session originated from a live text selection in another app,
    /// gating the「替换原文」button so screenshot OCR / clipboard / lookup / history never fire blind `⌘V`.
    private(set) var canReplaceSelection: Bool = false
    private(set) var explainTier: ModelTier = .fast
    private(set) var askTier: ModelTier = .fast
    private(set) var isLookupMode: Bool = false
    private(set) var lookupTier: ModelTier = .fast
    /// Lightweight plain-text temporary scratchpad mode (never persisted to disk or history).
    private(set) var isTempEditorMode: Bool = false
    var tempEditorText: String = ""
    /// Lightweight offline Codec Workbench mode (never persisted to disk or history).
    private(set) var isCodecWorkbenchMode: Bool = false
    private(set) var codecWorkbenchSessionID = UUID()
    var codecWorkbenchInput: String = ""
    var codecWorkbenchMode: CodecWorkbenchMode = .urlEncode
    private(set) var codecWorkbenchIsAutoDetected: Bool = false
    private(set) var codecWorkbenchFeatureHint: String?
    private var translateFallbackNotice: String?
    private var explainFallbackNotice: String?
    private var askFallbackNotice: String?
    var tierFallbackNotice: String? {
        switch activeAction {
        case .translate: translateFallbackNotice
        case .explain: explainFallbackNotice
        case .ask: askFallbackNotice
        case .pureOCR: nil
        }
    }
    private(set) var comparisonProviderIDs: Set<String> = []
    private var primarySlotIDs: Set<String> = []

    /// Tracks whether any Ask summary or follow-up stream is currently in-flight.
    var isAskStreaming: Bool {
        askSummaryState.isStreaming
            || askTurns.contains(where: { $0.answer.isStreaming })
    }

    /// Tracks whether any Explain or Ask LLM stream is currently in-flight.
    var isActionStreaming: Bool {
        explainState.isStreaming || isAskStreaming
    }

    // MARK: - Dependencies

    let registry: TranslationProviderRegistry
    private let permissionManager: any PermissionChecking
    private let grabSelection: @MainActor () async -> RichSourceDocument?
    private let captureOCR: @MainActor () async throws -> String
    private let captureScreenshot: @MainActor () async throws -> CapturedScreenshot
    private let ocrProvider: any OCRProvider
    private let resolveSmart: @MainActor () async -> SmartTranslationResult
    private let ocrPasteboard: NSPasteboard
    private let metadataService: ModelMetadataService
    private let frontmostBundleIDProvider: @MainActor () -> String?
    private let isCurrentAppActiveProvider: @MainActor () -> Bool
    private let historyStore: ActionHistoryStore?
    private let modelTierConfigProvider: @MainActor () -> ModelTierConfig
    private var currentSourceKind: HistorySourceKind = .selection
    private var recordedHistoryGeneration: Int = -1

    /// Invalidates capture actions that are still awaiting a result when a newer session starts.
    private var actionToken = 0
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var explainTask: Task<Void, Never>?
    private var askTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    /// Independent per-slot generation counters so Explain and Ask can stream concurrently in background.
    private var explainGeneration = 0
    private var askGeneration = 0
    private var inFlightExplainKey: SessionResultCache.Key?
    private var lastExplainKey: SessionResultCache.Key?
    private var inFlightAskSummaryKey: SessionResultCache.Key?
    private var lastAskSummaryKey: SessionResultCache.Key?
    private var inFlightAskTurnID: UUID?

    init(
        permissionManager: any PermissionChecking,
        registry: TranslationProviderRegistry,
        grabSelection: @escaping @MainActor () async -> RichSourceDocument? = TextSelectionManager.grabSelectedDocument,
        captureOCR: @escaping @MainActor () async throws -> String = ScreenCaptureOCR.captureAndRecognize,
        captureScreenshot: @escaping @MainActor () async throws -> CapturedScreenshot = ScreenCaptureOCR.captureScreenshot,
        ocrProvider: any OCRProvider = AppleVisionOCRProvider(),
        resolveSmart: @escaping @MainActor () async -> SmartTranslationResult = { await SmartTranslationResolver.resolve() },
        ocrPasteboard: NSPasteboard = .general,
        metadataService: ModelMetadataService = .shared,
        frontmostBundleIDProvider: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        isCurrentAppActiveProvider: @escaping @MainActor () -> Bool = {
            NSRunningApplication.current.isActive
        },
        historyStore: ActionHistoryStore? = nil,
        modelTierConfigProvider: @escaping @MainActor () -> ModelTierConfig = { ModelTierConfig.fromDefaults() }
    ) {
        self.permissionManager = permissionManager
        self.registry = registry
        self.grabSelection = grabSelection
        self.captureOCR = captureOCR
        self.captureScreenshot = captureScreenshot
        self.ocrProvider = ocrProvider
        self.resolveSmart = resolveSmart
        self.ocrPasteboard = ocrPasteboard
        self.metadataService = metadataService
        self.frontmostBundleIDProvider = frontmostBundleIDProvider
        self.isCurrentAppActiveProvider = isCurrentAppActiveProvider
        self.historyStore = historyStore
        self.modelTierConfigProvider = modelTierConfigProvider
        let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
        self.selectedExplainLensIDs = [defaultLensID]
        self.activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
    }

    // MARK: - Public Actions (Legacy + Phase 1)

    /// Triggered by the smart shortcut: selected content → invocation-time clipboard → manual input.
    @discardableResult
    func translateSmart(applySmartRouting: Bool = Defaults[.smartModeEnabled]) async -> SmartTranslationResult {
        let requestToken = beginAction()
        let result = await resolveSmart()
        guard !Task.isCancelled, requestToken == actionToken else { return .cancelled }

        releaseScreenshotContext()
        switch result {
        case let .selection(document):
            canReplaceSelection = !isCurrentAppActiveProvider()
            if applySmartRouting {
                applySmartSelection(document: document)
            } else {
                translate(document: document)
            }
        case let .clipboard(document):
            canReplaceSelection = false
            if applySmartRouting {
                applySmartSelection(document: document)
            } else {
                translate(document: document)
            }
        case .manualInput:
            canReplaceSelection = false
            prepareInputMode()
        case .cancelled:
            break
        }
        return result
    }

    /// Smart Mode selection entry: routes via `SmartIntentRouter` when `applySmartRouting` is true,
    /// otherwise preserves direct translate behavior.
    /// Pass `allowRichClipboardCapture: false` for recursive in-app selections so `captureRichText`
    /// never simulates `⌘C` against a background application.
    /// Pass `frontmostBundleIDOverride` (e.g. `AppIdentity.bundleIdentifier` for recursive in-app selection)
    /// so non-activating panel preview and execution use the exact same app context.
    func triggerSmartSelection(
        _ text: String,
        applySmartRouting: Bool = Defaults[.smartModeEnabled],
        allowRichClipboardCapture: Bool = true,
        frontmostBundleIDOverride: String? = nil
    ) async {
        releaseScreenshotContext()
        canReplaceSelection = allowRichClipboardCapture
        let document: RichSourceDocument
        if allowRichClipboardCapture,
           TextSelectionManager.isRichCaptureEnabled,
           let rich = await ClipboardGrabber.grabRichViaClipboard()
        {
            document = rich
        } else {
            document = RichSourceDocument(markdown: text, attachments: [:])
        }

        if applySmartRouting {
            var config = currentSmartConfig()
            config.isEnabled = true
            applySmartSelection(
                document: document,
                config: config,
                frontmostBundleIDOverride: frontmostBundleIDOverride
            )
        } else {
            translate(document: document)
        }
    }

    /// Applies pure-local `SmartIntentRouter` routing to a selected text document.
    func applySmartSelection(
        document: RichSourceDocument,
        config: SmartIntentConfig? = nil,
        frontmostBundleIDOverride: String? = nil
    ) {
        let effectiveConfig = config ?? currentSmartConfig()
        let decision = SmartIntentRouter.route(
            text: document.markdown,
            source: .selection,
            config: effectiveConfig,
            frontmostBundleID: frontmostBundleIDOverride ?? frontmostBundleIDProvider()
        )
        smartDecision = decision
        activePromptStyle = decision.promptStyle

        switch decision.recommendedSlot {
        case .translate:
            startTranslation(
                document.markdown,
                attachments: document.attachments,
                preserveScreenshot: false,
                promptStyle: decision.promptStyle
            )
        case .explain:
            prepareActionSession(with: document.markdown, slot: .explain)
            let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
            selectedExplainLensIDs = [defaultLensID]
            activePromptStyle = (decision.promptStyle == .explainError || decision.promptStyle == .keyPointsSummary)
                ? decision.promptStyle
                : Self.promptStyle(forSingleLensID: defaultLensID)
            smartDecision = decision
            startExplain()
        case .ask:
            prepareActionSession(with: document.markdown, slot: .ask)
            activePromptStyle = decision.promptStyle
            smartDecision = decision
            startAskSummary()
        case .pureOCR:
            prepareActionSession(with: document.markdown, slot: .pureOCR)
            smartDecision = decision
        }
    }

    func currentSmartConfig() -> SmartIntentConfig {
        let resolvedTarget = SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
        return SmartIntentConfig(
            isEnabled: Defaults[.smartModeEnabled],
            foreignLanguageThreshold: Defaults[.smartModeForeignThreshold],
            useFrontmostAppContext: Defaults[.smartModeUseAppContext],
            targetLanguage: resolvedTarget
        )
    }

    /// Triggered by keyboard shortcut: grab selected text → translate.
    @discardableResult
    func translateSelection() async -> ActionOutcome {
        let requestToken = beginAction()
        permissionManager.refresh()
        guard permissionManager.isAccessibilityGranted else {
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .translate
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Accessibility permission not granted. Open Settings to enable it.")
            return .present
        }

        guard let document = await grabSelection(),
              !document.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !Task.isCancelled,
              requestToken == actionToken
        else {
            return .preserve
        }

        releaseScreenshotContext()
        canReplaceSelection = !isCurrentAppActiveProvider()
        translate(document: document)
        return .present
    }

    /// Triggered by the floating trigger ball / capsule.
    /// Pass `allowRichClipboardCapture: false` for recursive in-app selections to avoid simulating `⌘C`.
    func translateTriggeredSelection(_ text: String, allowRichClipboardCapture: Bool = true) async {
        releaseScreenshotContext()
        canReplaceSelection = allowRichClipboardCapture
        if allowRichClipboardCapture,
           TextSelectionManager.isRichCaptureEnabled,
           let document = await ClipboardGrabber.grabRichViaClipboard()
        {
            translate(document: document)
        } else {
            translate(text)
        }
    }

    /// Triggered by the 4-action floating capsule (`翻译` / `解释` / `询问` / `纯OCR`).
    func triggerCapsuleAction(
        _ slot: PopupActionSlot,
        text: String,
        allowRichClipboardCapture: Bool = true
    ) async -> PureOCROutcome? {
        switch slot {
        case .translate:
            await translateTriggeredSelection(text, allowRichClipboardCapture: allowRichClipboardCapture)
            return nil
        case .explain:
            releaseScreenshotContext()
            canReplaceSelection = allowRichClipboardCapture
            isLookupMode = false
            prepareActionSession(with: text, slot: .explain)
            activeOCRAction = nil
            let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
            selectedExplainLensIDs = [defaultLensID]
            activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
            startExplain()
            return nil
        case .ask:
            releaseScreenshotContext()
            canReplaceSelection = allowRichClipboardCapture
            prepareActionSession(with: text, slot: .ask)
            startAskSummary()
            return nil
        case .pureOCR:
            canReplaceSelection = false
            return await performPureOCR()
        }
    }

    /// Triggered by a user-defined custom AI prompt inside the floating capsule「更多」menu.
    func triggerCustomPromptAction(
        title _: String,
        instruction: String,
        text: String,
        allowReplaceSelection: Bool = true
    ) {
        releaseScreenshotContext()
        canReplaceSelection = allowReplaceSelection
        isLookupMode = false
        prepareActionSession(with: text, slot: .ask)
        submitAskFollowUp(instruction)
    }

    /// Triggered by a first-level capsule button or「更多 ▾」preset for styled explanations
    /// (e.g. ELI5 "给 5 岁小孩讲懂" or KISS "极简核心"). Opens directly into the「解释」slot.
    func triggerStyledExplain(
        text: String,
        style: SmartPromptStyle,
        allowReplaceSelection: Bool = true
    ) {
        releaseScreenshotContext()
        canReplaceSelection = allowReplaceSelection
        isLookupMode = false
        prepareActionSession(with: text, slot: .explain)
        activeOCRAction = nil
        activePromptStyle = style
        selectedExplainLensIDs = [Self.lensID(for: style)]
        startExplain(forceRefresh: false)
    }

    /// Switches explanation mode (`标准` / `ELI5` / `KISS`) inside the「解释」slot.
    /// Hits `sessionCache` instantaneously when the selected style has already been generated for this text.
    func switchExplainStyle(_ style: SmartPromptStyle) {
        let targetID = Self.lensID(for: style)
        guard activeOCRAction != nil || activePromptStyle != style || selectedExplainLensIDs != [targetID] else { return }
        activeOCRAction = nil
        activePromptStyle = style
        selectedExplainLensIDs = [targetID]
        startExplain(forceRefresh: false)
    }

    /// Applies 1...3 selected explanation lenses (single-lens instant switch or multi-select combined analysis).
    /// Seamlessly carries over any highlighted selection when invoked directly from Pure OCR.
    func applyExplainLenses(
        _ lensIDs: [String],
        config: PopupToolbarConfig = Defaults[.popupToolbarConfig],
        forceRefresh: Bool = false
    ) {
        if activeAction == .pureOCR {
            applyPureOCRSelectionHandoffIfNeeded()
        }
        let resolved = config.resolveLenses(for: lensIDs)
        let normalizedIDs = resolved.map(\.id)
        activeOCRAction = nil
        selectedExplainLensIDs = normalizedIDs
        activePromptStyle = normalizedIDs.count == 1
            ? Self.promptStyle(forSingleLensID: normalizedIDs[0])
            : .standard
        activeAction = .explain
        globalError = nil
        resetTempEditorState()
        if phase == .idle, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .active
        }
        startExplain(forceRefresh: forceRefresh, toolbarConfig: config)
    }

    /// Runs a Screenshot / OCR special post-processing action (Table→Markdown, Formula→LaTeX, Code restore, etc.)
    /// on the current OCR selection (if highlighted) or full text, streaming cleanly into the Explain result card.
    func triggerOCRSpecialAction(_ action: OCRSpecialAction, forceRefresh: Bool = false) {
        if activeAction == .pureOCR {
            applyPureOCRSelectionHandoffIfNeeded()
        }
        activeOCRAction = action
        activeAction = .explain
        globalError = nil
        resetTempEditorState()
        if phase == .idle, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .active
        }
        startExplain(forceRefresh: forceRefresh)
    }

    private static func lensID(for style: SmartPromptStyle) -> String {
        switch style {
        case .eli5: BuiltInExplainLens.eli5.id
        case .kiss: BuiltInExplainLens.kiss.id
        default: BuiltInExplainLens.standard.id
        }
    }

    private static func promptStyle(forSingleLensID id: String) -> SmartPromptStyle {
        switch id {
        case BuiltInExplainLens.eli5.id: .eli5
        case BuiltInExplainLens.kiss.id: .kiss
        default: .standard
        }
    }

    /// Triggered by a built-in targeted translation preset inside the floating capsule「更多」menu
    /// (e.g.「译为地道英文」「译为简体中文」「译为自然日文」), overriding the target language for this session only.
    func triggerTargetedTranslation(
        text: String,
        targetLanguageCode: String,
        allowReplaceSelection: Bool = true
    ) {
        releaseScreenshotContext()
        canReplaceSelection = allowReplaceSelection
        isLookupMode = false
        startTranslation(
            text,
            attachments: [:],
            preserveScreenshot: false,
            promptStyle: .standard,
            cancelOtherActionTasks: false,
            overrideTargetLanguage: targetLanguageCode
        )
    }

    /// Replaces the currently selected text in the previously active app with `text`
    /// by snapshotting full pasteboard fidelity under `ClipboardGrabber.withStableAccess`,
    /// writing clean text, sending `⌘V`, and restoring the prior pasteboard only if unmodified.
    /// Returns `true` when Accessibility permission allowed posting `⌘V`, or `false` when blocked or fell back to copying only.
    @discardableResult
    func replaceSelectionInFrontmostApp(with text: String, dismissPopup: () -> Void) -> Bool {
        guard canReplaceSelection else { return false }
        let cleaned = MarkdownSupport.removingAttachmentPlaceholders(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }

        permissionManager.refresh()
        guard permissionManager.isAccessibilityGranted else {
            let pb = NSPasteboard.general
            ClipboardWriteCoordinator.suppressNextChange(matching: cleaned)
            pb.clearContents()
            pb.setString(cleaned, forType: .string)
            return false
        }

        dismissPopup()

        Task { @MainActor in
            _ = await ClipboardGrabber.withStableAccess { pb -> Bool? in
                ClipboardWriteCoordinator.beginInternalOperation()
                defer { ClipboardWriteCoordinator.endInternalOperation() }

                let savedItems: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).compactMap { item in
                    let pairs = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                        guard let data = item.data(forType: type) else { return nil }
                        return (type, data)
                    }
                    return pairs.isEmpty ? nil : pairs
                }

                pb.clearContents()
                pb.setString(cleaned, forType: .string)
                let expectedChangeCount = pb.changeCount

                try? await Task.sleep(for: .milliseconds(75))
                Self.postCommandVKeystroke()
                try? await Task.sleep(for: .milliseconds(360))

                // Only restore prior clipboard if the user did not copy something else in the meantime
                if pb.changeCount == expectedChangeCount {
                    pb.clearContents()
                    if !savedItems.isEmpty {
                        let restored = savedItems.map { pairs -> NSPasteboardItem in
                            let item = NSPasteboardItem()
                            for (type, data) in pairs {
                                item.setData(data, forType: type)
                            }
                            return item
                        }
                        pb.writeObjects(restored)
                    }
                }
                return true
            }
        }
        return true
    }

    private static func postCommandVKeystroke() {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true), // 'v'
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        else { return }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private static func hasInteractiveSecretBarcode(_ barcodes: [DetectedBarcodeItem]) -> Bool {
        barcodes.contains { item in
            switch item {
            case .wifi, .totp: true
            case .url, .text: false
            }
        }
    }

    /// Legacy OCR shortcut helper (kept for existing tests and explicit translate-after-OCR callers).
    @discardableResult
    func ocrAndTranslate() async -> ActionOutcome {
        let requestToken = beginAction()
        permissionManager.refresh()
        guard permissionManager.isScreenRecordingGranted else {
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .translate
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Screen recording permission not granted. Open Settings to enable it.")
            return .present
        }

        do {
            let text = try await captureOCR()
            guard !Task.isCancelled, requestToken == actionToken else {
                return .preserve
            }
            canReplaceSelection = false
            translate(text)
            return .present
        } catch OCRError.captureCancelled {
            return .preserve
        } catch is CancellationError {
            return .preserve
        } catch {
            guard requestToken == actionToken else { return .preserve }
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .translate
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .present
        }
    }

    /// Phase 1 Pure OCR entry (`⌥S` or capsule `纯OCR`).
    /// Never auto-translates. Retains compressed `CapturedScreenshot` in memory for原图 preview / VLM handoff.
    /// - When `silentCopyPreferred == true` and OCR text is non-empty: copies text to pasteboard,
    ///   releases screenshot immediately, and returns `.silentCopied` (caller shows light toast).
    /// - When OCR text is empty (pure chart/image): NEVER shows a red error or silent-drops —
    ///   opens Pure OCR popup in `OCR_IMAGE_ONLY` cobalt guide state with `👁 VLM 直识原图` CTA.
    /// Smart Screenshot OCR (`⌥S`): runs `SmartIntentRouter` when Smart Mode is enabled,
    /// smoothly falling back to legacy `performPureOCR` when Smart Mode is disabled.
    @discardableResult
    func performSmartOCR(
        silentCopyPreferred: Bool = Defaults[.pureOCRSilentCopy],
        applySmartRouting: Bool = Defaults[.smartModeEnabled],
        config: SmartIntentConfig? = nil,
        landingMode: ScreenshotOCRLandingMode = Defaults[.screenshotOCRLandingMode]
    ) async -> PureOCROutcome {
        if landingMode == .smart && !applySmartRouting {
            return await performPureOCR(silentCopyPreferred: silentCopyPreferred)
        }

        let requestToken = beginAction()
        permissionManager.refresh()
        guard permissionManager.isScreenRecordingGranted else {
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .pureOCR
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Screen recording permission not granted. Open Settings to enable it.")
            return .failed
        }

        do {
            let screenshot = try await captureScreenshot()
            guard !Task.isCancelled, requestToken == actionToken else { return .cancelled }
            let result = try await ocrProvider.recognize(screenshot: screenshot)
            guard !Task.isCancelled, requestToken == actionToken else { return .cancelled }

            var routingConfig = config ?? currentSmartConfig()
            if landingMode != .smart {
                // Keep code/error detection & empty-image (< 2 effective chars) VLM guide active
                // even when Smart Mode auto-routing is toggled off.
                routingConfig.isEnabled = true
            }
            let decision = SmartIntentRouter.route(
                text: result.text,
                source: .screenshot,
                config: routingConfig,
                frontmostBundleID: frontmostBundleIDProvider()
            )
            let hasSecretBarcode = Self.hasInteractiveSecretBarcode(result.barcodes)
            let isEmptyImage = decision.suggestVLMDirect && !hasSecretBarcode
            let effectiveSlot: PopupActionSlot
            if hasSecretBarcode {
                effectiveSlot = .pureOCR
            } else if isEmptyImage {
                effectiveSlot = .ask
            } else {
                switch landingMode {
                case .smart:
                    effectiveSlot = decision.recommendedSlot
                case .pureOCR:
                    effectiveSlot = .pureOCR
                case .explain:
                    effectiveSlot = .explain
                case .translate:
                    effectiveSlot = .translate
                }
            }

            // If routed to Pure OCR and user opted into silent copy with non-empty text
            // (never bypass interactive popup when Wi-Fi/TOTP QR action strip is present)
            if effectiveSlot == .pureOCR, silentCopyPreferred, !result.trimmedText.isEmpty, !hasSecretBarcode {
                let trimmed = result.trimmedText
                let copied = await ClipboardGrabber.withStableAccess(to: ocrPasteboard) { pasteboard -> Bool? in
                    guard !Task.isCancelled, requestToken == self.actionToken else { return false }
                    ClipboardWriteCoordinator.suppressNextChange(matching: trimmed)
                    pasteboard.clearContents()
                    return pasteboard.setString(trimmed, forType: .string)
                } ?? false
                if copied {
                    currentSourceKind = .screenshot
                    recordHistory(
                        action: .pureOCR,
                        sourceText: trimmed,
                        resultText: trimmed,
                        ocrEngine: result.engine.displayName
                    )
                }
                releaseScreenshotContext()
                canReplaceSelection = false
                return copied ? .silentCopied(characterCount: trimmed.count) : .cancelled
            }

            cancelAll()
            cancelActionTasks()
            clearCopyFeedback()
            sessionCache.removeAll()
            globalError = nil
            sourceAttachments = [:]
            providerStates = [:]
            activeSlots = []
            resetActionSlotStates()
            pureOCRSelectedText = ""
            isSourceCollapsed = false
            canReplaceSelection = false

            currentSourceKind = .screenshot
            capturedScreenshot = screenshot
            ocrResult = result
            fullOCRText = result.text
            sourceText = result.text
            microDataItems = LocalMicroDataDetector.detect(in: result.text)
            detectedBarcodes = result.barcodes
            smartDecision = decision
            let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
            activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
            resetTempEditorState()
            phase = .active

            if isEmptyImage {
                // Chart / image-only screenshot: route to Ask slot and display VLM direct confirmation banner
                askInputMode = .ocrToLLM
                activeAction = .ask
                return .presentEmptyImageGuide
            }

            switch effectiveSlot {
            case .translate:
                startTranslation(
                    result.text,
                    attachments: [:],
                    preserveScreenshot: true,
                    promptStyle: landingMode == .smart ? decision.promptStyle : .standard
                )
            case .explain:
                selectedExplainLensIDs = [defaultLensID]
                if decision.isCodeOrError {
                    activePromptStyle = .explainError
                } else if decision.promptStyle == .keyPointsSummary {
                    activePromptStyle = .keyPointsSummary
                } else {
                    activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
                }
                activeAction = .explain
                startExplain()
            case .ask:
                askInputMode = .ocrToLLM
                activeAction = .ask
                startAskSummary()
            case .pureOCR:
                askInputMode = result.isEmpty ? .vlmDirect : .ocrToLLM
                activeAction = .pureOCR
                if !result.isEmpty {
                    recordHistory(
                        action: .pureOCR,
                        sourceText: result.text,
                        resultText: result.text,
                        ocrEngine: result.engine.displayName
                    )
                }
            }
            return .presentPopup
        } catch OCRError.captureCancelled {
            return .cancelled
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard requestToken == actionToken else { return .cancelled }
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .pureOCR
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .failed
        }
    }

    @discardableResult
    func performPureOCR(silentCopyPreferred: Bool = Defaults[.pureOCRSilentCopy]) async -> PureOCROutcome {
        let requestToken = beginAction()
        permissionManager.refresh()
        guard permissionManager.isScreenRecordingGranted else {
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .pureOCR
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Screen recording permission not granted. Open Settings to enable it.")
            return .failed
        }

        do {
            let screenshot = try await captureScreenshot()
            guard !Task.isCancelled, requestToken == actionToken else {
                return .cancelled
            }
            let result = try await ocrProvider.recognize(screenshot: screenshot)
            guard !Task.isCancelled, requestToken == actionToken else {
                return .cancelled
            }

            let trimmed = result.trimmedText
            let hasSecretBarcode = Self.hasInteractiveSecretBarcode(result.barcodes)
            if silentCopyPreferred && !trimmed.isEmpty && !hasSecretBarcode {
                let copied = await ClipboardGrabber.withStableAccess(to: ocrPasteboard) { pasteboard -> Bool? in
                    guard !Task.isCancelled, requestToken == self.actionToken else { return false }
                    ClipboardWriteCoordinator.suppressNextChange(matching: trimmed)
                    pasteboard.clearContents()
                    return pasteboard.setString(trimmed, forType: .string)
                } ?? false
                releaseScreenshotContext()
                canReplaceSelection = false
                return copied ? .silentCopied(characterCount: trimmed.count) : .cancelled
            }

            cancelAll()
            cancelActionTasks()
            clearCopyFeedback()
            sessionCache.removeAll()
            globalError = nil
            sourceAttachments = [:]
            providerStates = [:]
            activeSlots = []
            resetActionSlotStates()
            pureOCRSelectedText = ""
            isSourceCollapsed = false
            canReplaceSelection = false

            currentSourceKind = .screenshot
            capturedScreenshot = screenshot
            ocrResult = result
            fullOCRText = result.text
            sourceText = result.text
            microDataItems = LocalMicroDataDetector.detect(in: result.text)
            detectedBarcodes = result.barcodes
            smartDecision = nil
            activePromptStyle = Self.promptStyle(forSingleLensID: Defaults[.popupToolbarConfig].effectiveDefaultLensID)
            askInputMode = result.isEmpty ? .vlmDirect : .ocrToLLM
            resetTempEditorState()
            activeAction = .pureOCR
            phase = .active
            if !result.isEmpty {
                recordHistory(
                    action: .pureOCR,
                    sourceText: result.text,
                    resultText: result.text,
                    ocrEngine: result.engine.displayName
                )
            }

            return result.isEmpty ? .presentEmptyImageGuide : .presentPopup
        } catch OCRError.captureCancelled {
            return .cancelled
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard requestToken == actionToken else { return .cancelled }
            releaseScreenshotContext()
            canReplaceSelection = false
            resetTempEditorState()
            activeAction = .pureOCR
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .failed
        }
    }

    /// How a silent-OCR attempt ended: toast on success, panel on failure, nothing on cancel.
    enum SilentOCROutcome: Sendable, Equatable {
        case copied
        case cancelled
        case failed
    }

    /// Triggered by the silent-OCR shortcut: screen capture → OCR → clipboard. No popup.
    @discardableResult
    func ocrToClipboard() async -> SilentOCROutcome {
        let requestToken = beginAction()
        permissionManager.refresh()
        guard permissionManager.isScreenRecordingGranted else {
            resetTempEditorState()
            phase = .active
            sourceText = ""
            globalError = String(localized: "Screen recording permission not granted. Open Settings to enable it.")
            return .failed
        }

        do {
            let text = try await captureOCR()
            guard !Task.isCancelled, requestToken == actionToken else {
                return .cancelled
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .cancelled }
            return await ClipboardGrabber.withStableAccess(to: ocrPasteboard) { pasteboard -> SilentOCROutcome? in
                guard !Task.isCancelled, requestToken == self.actionToken else { return .cancelled }
                ClipboardWriteCoordinator.suppressNextChange(matching: trimmed)
                pasteboard.clearContents()
                guard pasteboard.setString(trimmed, forType: .string) else { return .cancelled }
                return .copied
            } ?? .cancelled
        } catch OCRError.captureCancelled {
            return .cancelled
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard requestToken == actionToken else { return .cancelled }
            resetTempEditorState()
            phase = .active
            sourceText = ""
            globalError = String(localized: "OCR failed: \(error.localizedDescription)")
            return .failed
        }
    }

    /// Read clipboard text and translate directly.
    func translateClipboard() async {
        releaseScreenshotContext()
        canReplaceSelection = false
        if Defaults[.captureRichText],
           let payload = RichTextImporter.payload(from: ocrPasteboard),
           let document = await RichTextImporter.document(from: payload) {
            translate(document: document)
            return
        }
        guard let text = ocrPasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            resetTempEditorState()
            activeAction = .translate
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Clipboard is empty. Copy some text first.")
            return
        }
        translate(text)
    }

    /// Reset state and enter input mode (empty source input for manual typing).
    func prepareInputMode() {
        invalidatePendingAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        canReplaceSelection = false
        sessionCache.removeAll()
        globalError = nil
        sourceText = ""
        microDataItems = []
        detectedBarcodes = []
        smartDecision = nil
        activePromptStyle = Self.promptStyle(forSingleLensID: Defaults[.popupToolbarConfig].effectiveDefaultLensID)
        sourceAttachments = [:]
        detectedLanguage = nil
        targetLanguage = SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
        providerStates = [:]
        detectionResult = nil
        activeSlots = []
        resetActionSlotStates()
        activeAction = .translate
        isSourceCollapsed = false
        isLookupMode = false
        resetTempEditorState()
        phase = .active
    }

    // MARK: - Lightweight Temporary Editor Mode (Popup Scratchpad)

    private func resetTempEditorState() {
        isTempEditorMode = false
        tempEditorText = ""
        resetCodecWorkbenchState()
    }

    private func resetCodecWorkbenchState() {
        isCodecWorkbenchMode = false
        codecWorkbenchInput = ""
        codecWorkbenchIsAutoDetected = false
        codecWorkbenchFeatureHint = nil
    }

    /// Opens the popup in lightweight plain-text temporary edit mode pre-filled with `initialText`.
    /// Never writes to `ActionHistoryStore` or disk; closing/exiting clears all temporary state.
    func prepareTempEditorMode(initialText: String) {
        invalidatePendingAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        canReplaceSelection = false
        sessionCache.removeAll()
        globalError = nil
        sourceText = ""
        microDataItems = []
        detectedBarcodes = []
        smartDecision = nil
        sourceAttachments = [:]
        detectedLanguage = nil
        providerStates = [:]
        detectionResult = nil
        activeSlots = []
        resetActionSlotStates()
        activeAction = .translate
        isSourceCollapsed = false
        isLookupMode = false
        resetCodecWorkbenchState()
        isTempEditorMode = true
        tempEditorText = initialText
        phase = .active
    }

    /// Clears temporary scratchpad state cleanly.
    func exitTempEditorMode() {
        resetTempEditorState()
    }

    /// Copies the current temporary scratchpad text to the pasteboard (suppressing clipboard self-trigger).
    @discardableResult
    func copyTempEditorText() -> String? {
        let value = tempEditorText
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        ClipboardWriteCoordinator.suppressNextChange(matching: value)
        ocrPasteboard.clearContents()
        ocrPasteboard.setString(value, forType: .string)
        return value
    }

    /// Hands the edited temporary draft into regular translation mode, exiting temp edit mode.
    @discardableResult
    func handoffTempEditorToTranslate() -> Bool {
        let draft = tempEditorText.trimmingCharacters(in: .whitespacesAndNewlines)
        resetTempEditorState()
        guard !draft.isEmpty else { return false }
        isLookupMode = false
        canReplaceSelection = false
        translate(draft)
        return true
    }

    // MARK: - Lightweight Offline Codec Workbench Mode

    /// Shared target model resolution for Codec Workbench AI handoff, matching the exact `.ask` slot
    /// resolution used by `handoffCodecWorkbenchToAI` (`triggerCustomPromptAction` -> `submitAskFollowUp`).
    func resolveCodecAITargetResolution() -> ModelTierResolution {
        resolveActionLLMResolution(tier: askTier, allowAskOverride: true)
    }

    /// Returns `true` when the active Codec Workbench AI target (`.ask` slot, including `askProviderOverrideID`)
    /// routes to a non-local model (cloud LLM or gateway), triggering the inline sensitive credential warning.
    var isCodecAITargetCloudLLM: Bool {
        let resolution = resolveCodecAITargetResolution()
        guard let provider = resolution.provider else { return true }
        let badge = PrivacyBadgeKind.forProvider(provider, isVLMDirect: false)
        if case .localModel = badge {
            return false
        }
        return true
    }

    /// Opens the popup in lightweight offline Codec Workbench mode (preview first, never writes clipboard).
    func prepareCodecWorkbenchMode(
        initialText: String,
        initialMode: CodecWorkbenchMode? = nil,
        isAutoDetected: Bool = false
    ) {
        invalidatePendingAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        canReplaceSelection = false
        sessionCache.removeAll()
        globalError = nil
        sourceText = ""
        microDataItems = []
        detectedBarcodes = []
        smartDecision = nil
        sourceAttachments = [:]
        detectedLanguage = nil
        providerStates = [:]
        detectionResult = nil
        activeSlots = []
        resetActionSlotStates()
        activeAction = .translate
        isSourceCollapsed = false
        isLookupMode = false
        isTempEditorMode = false
        tempEditorText = ""

        let detected = CodecWorkbenchEngine.detectMode(for: initialText)
        codecWorkbenchInput = initialText
        if let initialMode {
            codecWorkbenchMode = initialMode
            codecWorkbenchIsAutoDetected = isAutoDetected
            codecWorkbenchFeatureHint = detected.featureHint
        } else {
            codecWorkbenchMode = detected.mode
            codecWorkbenchIsAutoDetected = detected.isAutoDetected
            codecWorkbenchFeatureHint = detected.featureHint
        }
        isCodecWorkbenchMode = true
        codecWorkbenchSessionID = UUID()
        phase = .active
    }

    func exitCodecWorkbenchMode() {
        resetCodecWorkbenchState()
    }

    /// Writes the full transformed output of `outcome` to the pasteboard only when explicitly triggered by the user.
    /// Sensitive outputs (JWT, HMAC, detected secrets) automatically carry `ConcealedType` + `TransientType`.
    @discardableResult
    func copyCodecWorkbenchResult(_ outcome: CodecTransformOutcome) -> String? {
        guard outcome.hasValidOutput else { return nil }
        let value = outcome.output
        ClipboardWriteCoordinator.suppressNextChange(matching: value)
        ocrPasteboard.clearContents()
        if outcome.isSensitive {
            let pbItem = NSPasteboardItem()
            pbItem.setString(value, forType: .string)
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            ocrPasteboard.writeObjects([pbItem])
        } else {
            ocrPasteboard.setString(value, forType: .string)
        }
        return value
    }

    /// Hands off the workbench input (never any HMAC secret key) to the AI Ask pipeline.
    @discardableResult
    func handoffCodecWorkbenchToAI(
        text: String,
        mode: CodecWorkbenchMode,
        redactSensitive: Bool
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        resetCodecWorkbenchState()
        guard !trimmed.isEmpty else { return false }
        _ = resolveCodecAITargetResolution()
        let payload: String
        let instruction: String
        if redactSensitive {
            let outcome = CodecWorkbenchEngine.transform(trimmed, mode: mode, secretKey: "")
            let prepared = CodecWorkbenchEngine.prepareRedactedAIPayload(
                input: trimmed,
                mode: mode,
                outcome: outcome
            )
            payload = prepared.payload
            if prepared.usedOfflineDecodedOutput {
                instruction = String(
                    localized: "以下内容已在本地完成离线解码与敏感凭据脱敏（模式为「\(mode.displayTitle)」），请基于脱敏后的结果简明说明其结构与含义。"
                )
            } else {
                instruction = String(
                    localized: "请识别并解码/解析以下已脱敏内容（用户在编解码工作台当前选择的模式为「\(mode.displayTitle)」），先给出清晰的解码或格式化结果，再简明说明结构与含义。"
                )
            }
        } else {
            payload = trimmed
            instruction = String(
                localized: "请识别并解码/解析以下内容（用户在编解码工作台当前选择的模式为「\(mode.displayTitle)」），先给出清晰的解码或格式化结果，再简明说明结构与含义。"
            )
        }
        triggerCustomPromptAction(
            title: String(localized: "AI 辅助解码"),
            instruction: instruction,
            text: payload,
            allowReplaceSelection: false
        )
        return true
    }

    // MARK: - Phase 2.5 Lightweight Lookup Mode (`输入查词`)

    static func actionSlot(for lookupMode: LookupMode) -> PopupActionSlot {
        switch lookupMode {
        case .lookup, .translate: .translate
        case .explain: .explain
        case .ask: .ask
        }
    }

    /// Prepare the popup in streamlined Lookup mode (`输入查词`).
    /// When `initialQuery` is nil or blank, enters compact empty state (~132pt height).
    /// When `initialQuery` is provided (e.g. via `moepeekplus://lookup` or CLI `peek`), executes immediately.
    func prepareLookupMode(initialQuery: String? = nil, mode: LookupMode = .lookup) {
        let targetSlot = Self.actionSlot(for: mode)
        prepareInputMode()
        isLookupMode = true
        activeAction = targetSlot

        if let initialQuery {
            let trimmed = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                submitLookupQuery(trimmed, slot: targetSlot)
            }
        }
    }

    /// Submit a query from the Lookup input bar or URL router in the requested (or current) mode.
    func submitLookupQuery(_ rawQuery: String, slot: PopupActionSlot? = nil) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSlot: PopupActionSlot = {
            let candidate = slot ?? activeAction
            return candidate == .pureOCR ? .translate : candidate
        }()

        resetTempEditorState()
        isLookupMode = true
        if trimmed.isEmpty {
            clearLookupQuery()
            activeAction = resolvedSlot
            return
        }

        switch resolvedSlot {
        case .translate:
            activeAction = .translate
            startTranslation(trimmed, attachments: [:], preserveScreenshot: false)
        case .explain:
            prepareActionSession(with: trimmed, slot: .explain)
            let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
            selectedExplainLensIDs = [defaultLensID]
            activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
            startExplain(forceRefresh: true)
        case .ask:
            prepareActionSession(with: trimmed, slot: .ask)
            startAskSummary(forceRefresh: true)
        case .pureOCR:
            activeAction = .translate
            startTranslation(trimmed, attachments: [:], preserveScreenshot: false)
        }
    }

    /// Clear input and transient results while remaining in empty Lookup mode.
    func clearLookupQuery() {
        invalidatePendingAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        sessionCache.removeAll()
        sourceText = ""
        sourceAttachments = [:]
        detectedLanguage = nil
        providerStates = [:]
        activeSlots = []
        resetActionSlotStates()
        globalError = nil
        microDataItems = []
        detectedBarcodes = []
        isLookupMode = true
        resetTempEditorState()
        phase = .active
    }

    /// Retry the current Lookup query in the active slot.
    func retryLookupQuery() {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submitLookupQuery(trimmed, slot: activeAction)
    }

    /// Active model tier displayed by `ModelTierToggleView` in Lookup mode.
    var activeLookupTier: ModelTier {
        switch activeAction {
        case .explain: explainTier
        case .ask: askTier
        case .translate, .pureOCR: lookupTier
        }
    }

    /// Switch Fast / Advanced model tier inside Lookup mode.
    func switchLookupTier(_ tier: ModelTier) {
        guard tier == .fast || tier == .advanced else { return }
        let explainChanged = explainTier != tier
        let askChanged = askTier != tier || askProviderOverrideID != nil
        lookupTier = tier
        explainTier = tier
        askTier = tier
        askProviderOverrideID = nil

        if explainChanged {
            cancelExplainTask()
        }
        if askChanged {
            cancelAskTask()
        }

        let hasQuery = !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasQuery else { return }
        switch activeAction {
        case .explain:
            startExplain(forceRefresh: false)
        case .ask:
            startAskSummary(forceRefresh: false)
        case .translate, .pureOCR:
            break
        }
    }

    /// Recomputes `microDataItems` for Pure OCR prioritizing non-empty `pureOCRSelectedText`
    /// and falling back to `pureOCRDisplayText` (`fullOCRText` / `sourceText`) when cleared.
    private func refreshPureOCRMicroData() {
        let selectedTrimmed = pureOCRSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selectedTrimmed.isEmpty {
            microDataItems = LocalMicroDataDetector.detect(in: selectedTrimmed)
        } else {
            let baseText = pureOCRDisplayText.trimmingCharacters(in: .whitespacesAndNewlines)
            microDataItems = baseText.isEmpty ? [] : LocalMicroDataDetector.detect(in: baseText)
        }
    }

    /// Updates editable OCR text when the user edits inside `PureOCRView`.
    func updatePureOCRText(_ newText: String) {
        guard newText != pureOCRDisplayText || newText != sourceText else { return }
        cancelAll()
        cancelActionTasks()
        translationGeneration += 1
        if capturedScreenshot != nil || ocrResult != nil || !fullOCRText.isEmpty {
            fullOCRText = newText
        }
        sourceText = newText
        sessionCache.removeAll()
        providerStates = [:]
        resetActionSlotStates()
        refreshPureOCRMicroData()
    }

    /// Applies selection-prioritized Pure OCR text handoff (if `pureOCRSelectedText` is non-empty)
    /// while preserving `fullOCRText` and `capturedScreenshot` in memory.
    /// If no selection is active after a previous partial handoff narrowed `sourceText`,
    /// restores `sourceText` to `fullOCRText` so the newly requested action matches what Pure OCR displays.
    private func applyPureOCRSelectionHandoffIfNeeded() {
        let selectedTrimmed = pureOCRSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selectedTrimmed.isEmpty {
            if fullOCRText.isEmpty, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fullOCRText = sourceText
            }
            if selectedTrimmed != sourceText.trimmingCharacters(in: .whitespacesAndNewlines) {
                cancelAll()
                cancelActionTasks()
                translationGeneration += 1
                sourceText = selectedTrimmed
                sessionCache.removeAll()
                providerStates = [:]
                resetActionSlotStates()
            }
            pureOCRSelectedText = ""
            microDataItems = LocalMicroDataDetector.detect(in: selectedTrimmed)
            return
        }

        let fullTrimmed = fullOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fullTrimmed.isEmpty, fullTrimmed != sourceText.trimmingCharacters(in: .whitespacesAndNewlines) {
            cancelAll()
            cancelActionTasks()
            translationGeneration += 1
            sourceText = fullOCRText
            sessionCache.removeAll()
            providerStates = [:]
            resetActionSlotStates()
            microDataItems = LocalMicroDataDetector.detect(in: fullOCRText)
        }
    }

    /// Handoff from Pure OCR to `翻译` / `解释` / `询问` inside the same popup panel,
    /// prioritizing non-empty `pureOCRSelectedText` and preserving `fullOCRText` & `capturedScreenshot` in memory.
    func handoffFromPureOCR(to slot: PopupActionSlot, forceVLMDirect: Bool = false) {
        if slot == .ask && forceVLMDirect {
            pureOCRSelectedText = ""
        } else {
            applyPureOCRSelectionHandoffIfNeeded()
        }

        if slot == .explain {
            let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
            activeOCRAction = nil
            selectedExplainLensIDs = [defaultLensID]
            activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
        } else if slot == .ask {
            askInputMode = forceVLMDirect || (ocrResult?.isEmpty == true && capturedScreenshot != nil)
                ? .vlmDirect
                : .ocrToLLM
        }

        selectAction(slot, applyPureOCRHandoff: false)
    }

    /// Switches the active slot in the 4-slot popup top bar (`⌘1` ~ `⌘4`).
    /// In-flight API tasks on other tabs keep running in the background and update their state/cache
    /// so returning to a tab immediately shows live progress or completed results.
    /// When leaving `.pureOCR` with a non-empty selection that differs from `sourceText`,
    /// automatically hands off the selected text (resetting stale tasks for the old text)
    /// while retaining `fullOCRText` & `capturedScreenshot` in memory.
    func selectAction(_ slot: PopupActionSlot) {
        selectAction(slot, applyPureOCRHandoff: true)
    }

    private func selectAction(_ slot: PopupActionSlot, applyPureOCRHandoff: Bool) {
        guard phase == .active else { return }
        let wasPureOCR = activeAction == .pureOCR
        if applyPureOCRHandoff && wasPureOCR && slot != .pureOCR {
            applyPureOCRSelectionHandoffIfNeeded()
        }
        activeAction = slot
        globalError = nil

        switch slot {
        case .translate:
            let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if providerStates.isEmpty, !trimmed.isEmpty {
                startTranslation(
                    trimmed,
                    attachments: sourceAttachments,
                    preserveScreenshot: true,
                    cancelOtherActionTasks: false
                )
            }

        case .explain:
            if wasPureOCR {
                activeOCRAction = nil
            }
            if selectedExplainLensIDs.isEmpty {
                selectedExplainLensIDs = [Defaults[.popupToolbarConfig].effectiveDefaultLensID]
            }
            if activeOCRAction == nil,
               activePromptStyle != .explainError,
               activePromptStyle != .keyPointsSummary,
               selectedExplainLensIDs.count == 1
            {
                activePromptStyle = Self.promptStyle(forSingleLensID: selectedExplainLensIDs[0])
            }
            startExplain()

        case .ask:
            if capturedScreenshot == nil {
                askInputMode = .ocrToLLM
            }
            if smartDecision?.suggestVLMDirect == true,
               capturedScreenshot != nil,
               askInputMode != .vlmDirect,
               askTask == nil,
               askSummaryState == .idle,
               askTurns.isEmpty
            {
                // Keep waiting for explicit user VLM confirmation until they opt in or start Ask.
                askSummaryState = .idle
            } else {
                startAskSummary()
            }

        case .pureOCR:
            refreshPureOCRMicroData()
        }
    }

    /// Switches Ask between `OCR→LLM` text mode and `VLM 直识原图` multimodal mode.
    func setAskInputMode(_ mode: AskInputMode) {
        if mode == .vlmDirect, capturedScreenshot == nil {
            return
        }
        guard askInputMode != mode || visionGuardState != nil else { return }
        cancelAskTask()
        askInputMode = mode
        visionGuardState = nil
        askTurns = []
        askSummaryState = .idle
        lastAskSummaryKey = nil
        askFallbackNotice = nil
        startAskSummary()
    }

    /// Switches Ask's LLM provider to a configured vision model from the 3-way guard card and immediately retries VLM.
    func selectVisionProvider(id providerID: String) {
        cancelAskTask()
        askProviderOverrideID = providerID
        visionGuardState = nil
        askInputMode = .vlmDirect
        askTurns = []
        askSummaryState = .idle
        lastAskSummaryKey = nil
        askFallbackNotice = nil
        startAskSummary(forceRefresh: true)
    }

    /// Stops active Explain and/or Ask streaming task(s) without writing partial output into `sessionCache`.
    /// Passing `slot` stops only that tab's stream without disrupting background work on other tabs.
    func stopActionStreaming(for slot: PopupActionSlot? = nil) {
        let shouldStopExplain = (slot == nil || slot == .explain)
        let shouldStopAsk = (slot == nil || slot == .ask)

        if shouldStopExplain {
            cancelExplainTask(settleState: true)
        }

        if shouldStopAsk {
            cancelAskTask(settleState: true)
        }
    }

    func toggleSourceCollapsed() {
        isSourceCollapsed.toggle()
    }

    // MARK: - Explain & Ask Streaming

    func startExplain(
        forceRefresh: Bool = false,
        toolbarConfig: PopupToolbarConfig = Defaults[.popupToolbarConfig]
    ) {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelExplainTask()
            lastExplainKey = nil
            explainState = .error(message: String(localized: "暂无可解释的文本内容"))
            return
        }

        let resolution = resolveActionLLMResolution(tier: explainTier, allowAskOverride: false)
        explainFallbackNotice = resolution.fallbackNotice
        guard let provider = resolution.provider else {
            cancelExplainTask()
            lastExplainKey = nil
            explainModelName = ""
            explainPrivacyBadgeKind = .cloudLLM
            explainState = .error(message: String(localized: "请先在设置中配置至少一个 LLM 服务（如 OpenAI / Anthropic / DeepSeek / Ollama）。"))
            return
        }

        let modelID = VisionCapabilityChecker.modelID(for: provider)
        explainModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
        explainPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: false)

        let style = activePromptStyle
        let resolvedLenses = toolbarConfig.resolveLenses(for: selectedExplainLensIDs)
        let cacheMode: String
        let systemPrompt: String
        let userPrompt: String

        if let ocrAction = activeOCRAction {
            cacheMode = "explain:ocr:\(ocrAction.rawValue)"
            let pair = ActionPromptTemplates.ocrSpecialActionPrompts(for: ocrAction, text: trimmed)
            systemPrompt = pair.system
            userPrompt = pair.user
        } else if (style == .explainError || style == .keyPointsSummary)
            && selectedExplainLensIDs == [toolbarConfig.effectiveDefaultLensID]
        {
            cacheMode = "explain:\(style.rawValue)"
            if style == .explainError {
                systemPrompt = ActionPromptTemplates.explainErrorSystemPrompt
                userPrompt = ActionPromptTemplates.explainErrorUserPrompt(for: trimmed)
            } else {
                systemPrompt = ActionPromptTemplates.keyPointsSummarySystemPrompt
                userPrompt = ActionPromptTemplates.keyPointsSummaryUserPrompt(for: trimmed)
            }
        } else if resolvedLenses.count == 1, let singleBuiltIn = resolvedLenses[0].builtIn,
                  singleBuiltIn == .standard || singleBuiltIn == .eli5 || singleBuiltIn == .kiss
        {
            let effectiveStyle: SmartPromptStyle = switch singleBuiltIn {
            case .eli5: .eli5
            case .kiss: .kiss
            default: .standard
            }
            cacheMode = "explain:\(effectiveStyle.rawValue)"
            let pair = ActionPromptTemplates.multiLensExplainPrompts(lenses: resolvedLenses, text: trimmed)
            systemPrompt = pair.system
            userPrompt = pair.user
        } else {
            cacheMode = "explain:lenses:\(resolvedLenses.map(\.id).joined(separator: "+"))"
            let pair = ActionPromptTemplates.multiLensExplainPrompts(lenses: resolvedLenses, text: trimmed)
            systemPrompt = pair.system
            userPrompt = pair.user
        }

        let cacheKey = SessionResultCache.Key(
            contentHash: SessionResultCache.contentHash(for: trimmed),
            action: .explain,
            modeOrLangPair: cacheMode,
            modelID: modelID
        )

        if !forceRefresh {
            if explainTask != nil, inFlightExplainKey == cacheKey {
                return
            }
            if let cached = sessionCache.value(for: cacheKey) {
                cancelExplainTask()
                lastExplainKey = cacheKey
                explainState = .completed(text: cached)
                return
            }
            if explainTask == nil, lastExplainKey == cacheKey {
                switch explainState {
                case .completed, .error:
                    return
                case .idle, .loading, .streaming:
                    break
                }
            }
        }

        cancelExplainTask()
        explainGeneration &+= 1
        let gen = explainGeneration
        inFlightExplainKey = cacheKey
        lastExplainKey = cacheKey
        explainState = .loading

        explainTask = Task { [weak self] in
            guard let self else { return }
            await self.streamIntoExplain(
                provider: provider,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                cacheKey: cacheKey,
                generation: gen
            )
        }
    }

    func startAskSummary(forceRefresh: Bool = false) {
        if askInputMode == .vlmDirect {
            guard let screenshot = capturedScreenshot else {
                askInputMode = .ocrToLLM
                startAskSummary(forceRefresh: forceRefresh)
                return
            }

            let resolution = resolveAskVisionResolution()
            askFallbackNotice = resolution.fallbackNotice

            guard let provider = resolution.provider else {
                cancelAskTask()
                lastAskSummaryKey = nil
                let textFallback = resolveActionLLMResolution(tier: askTier, allowAskOverride: false).provider
                let fallbackModelID = textFallback.map { VisionCapabilityChecker.modelID(for: $0) } ?? ""
                askModelName = textFallback.map { Self.formattedAskModelName(provider: $0, modelID: fallbackModelID) } ?? ""
                visionGuardState = VisionGuardState(
                    currentProviderName: textFallback?.displayName ?? String(localized: "未配置视觉模型"),
                    currentModelID: fallbackModelID,
                    availableVisionProviders: [],
                    hasOCRText: !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                askSummaryState = .idle
                return
            }

            let modelID = VisionCapabilityChecker.modelID(for: provider)
            askModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
            askPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: true)

            // Pre-flight non-vision guard: 0 network requests / 0 subprocess spawns when provider or model lacks vision support!
            if !VisionCapabilityChecker.supportsVision(provider: provider, modelID: modelID, metadataService: metadataService) {
                cancelAskTask()
                lastAskSummaryKey = nil
                let visionProviders = VisionCapabilityChecker.configuredVisionProviders(
                    in: registry,
                    metadataService: metadataService
                ).map { candidate in
                    VisionCapabilityChecker.VisionProviderCandidate(
                        id: candidate.id,
                        providerID: candidate.id,
                        displayName: candidate.displayName,
                        modelID: VisionCapabilityChecker.modelID(for: candidate)
                    )
                }
                visionGuardState = VisionGuardState(
                    currentProviderName: provider.displayName,
                    currentModelID: modelID,
                    availableVisionProviders: visionProviders,
                    hasOCRText: !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                askSummaryState = .idle
                return
            }

            visionGuardState = nil
            let cacheKey = SessionResultCache.Key(
                contentHash: screenshot.imageHash,
                action: .ask,
                modeOrLangPair: "ask:vlm-direct",
                modelID: modelID
            )
            if !forceRefresh {
                if askTask != nil {
                    if inFlightAskSummaryKey == cacheKey
                        || (inFlightAskTurnID != nil && (lastAskSummaryKey == nil || lastAskSummaryKey == cacheKey))
                    {
                        return
                    }
                }
                if let cached = sessionCache.value(for: cacheKey) {
                    cancelAskTask()
                    lastAskSummaryKey = cacheKey
                    askSummaryState = .completed(text: cached)
                    return
                }
                if askTask == nil, lastAskSummaryKey == cacheKey {
                    switch askSummaryState {
                    case .completed, .error:
                        return
                    case .idle, .loading, .streaming:
                        break
                    }
                }
            }

            cancelAskTask()
            askGeneration &+= 1
            let gen = askGeneration
            inFlightAskSummaryKey = cacheKey
            lastAskSummaryKey = cacheKey
            askSummaryState = .loading

            askTask = Task { [weak self] in
                guard let self else { return }
                await self.streamIntoAskSummary(
                    provider: provider,
                    systemPrompt: ActionPromptTemplates.vlmSystemPrompt,
                    userPrompt: ActionPromptTemplates.vlmInitialUserPrompt,
                    imagePayload: screenshot.jpegData,
                    cacheKey: cacheKey,
                    generation: gen
                )
            }
            return
        }

        // OCR -> LLM text mode
        let resolution = resolveActionLLMResolution(tier: askTier, allowAskOverride: true)
        askFallbackNotice = resolution.fallbackNotice
        guard let provider = resolution.provider else {
            cancelAskTask()
            lastAskSummaryKey = nil
            askModelName = ""
            askPrivacyBadgeKind = .cloudLLM
            visionGuardState = nil
            askSummaryState = .error(message: String(localized: "请先在设置中配置至少一个 LLM 服务（如 OpenAI / Anthropic / DeepSeek / Ollama）。"))
            return
        }

        let modelID = VisionCapabilityChecker.modelID(for: provider)
        askModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
        askPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: false)

        visionGuardState = nil
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelAskTask()
            lastAskSummaryKey = nil
            if capturedScreenshot != nil {
                askSummaryState = .error(message: String(localized: "未识别到文字，可切换至「👁 VLM 直识原图」分析截图内容。"))
            } else {
                askSummaryState = .error(message: String(localized: "暂无可分析的文本内容"))
            }
            return
        }

        let cacheKey = SessionResultCache.Key(
            contentHash: SessionResultCache.contentHash(for: trimmed),
            action: .ask,
            modeOrLangPair: "ask:ocr-llm",
            modelID: modelID
        )
        if !forceRefresh {
            if askTask != nil {
                if inFlightAskSummaryKey == cacheKey
                    || (inFlightAskTurnID != nil && (lastAskSummaryKey == nil || lastAskSummaryKey == cacheKey))
                {
                    return
                }
            }
            if let cached = sessionCache.value(for: cacheKey) {
                cancelAskTask()
                lastAskSummaryKey = cacheKey
                askSummaryState = .completed(text: cached)
                return
            }
            if askTask == nil, lastAskSummaryKey == cacheKey {
                switch askSummaryState {
                case .completed, .error:
                    return
                case .idle, .loading, .streaming:
                    break
                }
            }
        }

        cancelAskTask()
        askGeneration &+= 1
        let gen = askGeneration
        inFlightAskSummaryKey = cacheKey
        lastAskSummaryKey = cacheKey
        askSummaryState = .loading

        askTask = Task { [weak self] in
            guard let self else { return }
            await self.streamIntoAskSummary(
                provider: provider,
                systemPrompt: ActionPromptTemplates.askSummarySystemPrompt,
                userPrompt: ActionPromptTemplates.askSummaryUserPrompt(for: trimmed),
                imagePayload: nil,
                cacheKey: cacheKey,
                generation: gen
            )
        }
    }

    func submitAskFollowUp(_ rawQuestion: String) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }

        let isVLMDirect = askInputMode == .vlmDirect && capturedScreenshot != nil
        let resolution = isVLMDirect
            ? resolveAskVisionResolution()
            : resolveActionLLMResolution(tier: askTier, allowAskOverride: true)
        askFallbackNotice = resolution.fallbackNotice
        guard let provider = resolution.provider else {
            if isVLMDirect {
                startAskSummary()
                return
            }
            askModelName = ""
            askPrivacyBadgeKind = .cloudLLM
            askTurns.append(AskTurn(
                question: question,
                answer: .error(message: String(localized: "请先在设置中配置至少一个 LLM 服务。"))
            ))
            return
        }

        let modelID = VisionCapabilityChecker.modelID(for: provider)
        askModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
        askPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: isVLMDirect)

        let imagePayload: Data?
        let systemPrompt: String
        let userPrompt: String
        let history: [(question: String, answer: String)] = askTurns.compactMap { turn in
            guard let text = turn.answer.copyableText else { return nil }
            return (turn.question, text)
        }

        if isVLMDirect, let screenshot = capturedScreenshot {
            if !VisionCapabilityChecker.supportsVision(provider: provider, modelID: modelID, metadataService: metadataService) {
                startAskSummary()
                return
            }
            imagePayload = screenshot.jpegData
            systemPrompt = ActionPromptTemplates.vlmSystemPrompt
            userPrompt = ActionPromptTemplates.vlmFollowUpUserPrompt(history: history, question: question)
            if lastAskSummaryKey == nil {
                lastAskSummaryKey = SessionResultCache.Key(
                    contentHash: screenshot.imageHash,
                    action: .ask,
                    modeOrLangPair: "ask:vlm-direct",
                    modelID: modelID
                )
            }
        } else {
            imagePayload = nil
            systemPrompt = ActionPromptTemplates.askFollowUpSystemPrompt
            userPrompt = ActionPromptTemplates.askFollowUpUserPrompt(
                sourceText: sourceText,
                history: history,
                question: question
            )
            if lastAskSummaryKey == nil {
                let trimmedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSource.isEmpty {
                    lastAskSummaryKey = SessionResultCache.Key(
                        contentHash: SessionResultCache.contentHash(for: trimmedSource),
                        action: .ask,
                        modeOrLangPair: "ask:ocr-llm",
                        modelID: modelID
                    )
                }
            }
        }

        cancelAskTask()
        let turn = AskTurn(question: question, answer: .loading)
        askTurns.append(turn)
        let turnID = turn.id

        askGeneration &+= 1
        let gen = askGeneration
        inFlightAskTurnID = turnID

        askTask = Task { [weak self] in
            guard let self else { return }
            await self.streamIntoAskTurn(
                turnID: turnID,
                provider: provider,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                imagePayload: imagePayload,
                generation: gen
            )
        }
    }

    /// Translate text with all enabled providers in parallel.
    func translate(_ text: String) {
        startTranslation(
            text,
            attachments: SourceAttachmentReference.retainedAttachments(sourceAttachments, referencedIn: text),
            preserveScreenshot: capturedScreenshot != nil
        )
    }

    func translate(document: RichSourceDocument) {
        startTranslation(document.markdown, attachments: document.attachments, preserveScreenshot: false)
    }

    private func prepareActionSession(with text: String, slot: PopupActionSlot) {
        invalidatePendingAction()
        clearCopyFeedback()
        globalError = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let textChanged = trimmed != sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if textChanged {
            cancelAll()
            cancelActionTasks()
            sessionCache.removeAll()
            providerStates = [:]
            activeSlots = []
            resetActionSlotStates()
            sourceText = trimmed
        }
        microDataItems = LocalMicroDataDetector.detect(in: trimmed)
        detectedBarcodes = []
        sourceAttachments = [:]
        activeAction = slot
        isSourceCollapsed = false
        resetTempEditorState()
        phase = .active
    }

    private func startTranslation(
        _ text: String,
        attachments: [String: SourceImageAttachment],
        preserveScreenshot: Bool,
        promptStyle: SmartPromptStyle = .standard,
        cancelOtherActionTasks: Bool = false,
        overrideTargetLanguage: String? = nil
    ) {
        invalidatePendingAction()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if !preserveScreenshot {
                releaseScreenshotContext()
            }
            resetTempEditorState()
            activeAction = .translate
            phase = .active
            sourceText = ""
            microDataItems = []
            globalError = String(localized: "Empty text")
            return
        }

        let existingTrimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let textChanged = trimmed != existingTrimmed
        let releasingScreenshot = !preserveScreenshot && capturedScreenshot != nil
        let wasVLMDirect = askInputMode == .vlmDirect

        cancelAll()
        if textChanged || cancelOtherActionTasks {
            cancelActionTasks()
        } else if releasingScreenshot && wasVLMDirect {
            cancelAskTask(settleState: false)
            askSummaryState = .idle
            askTurns = []
            lastAskSummaryKey = nil
            askFallbackNotice = nil
            visionGuardState = nil
        }
        clearCopyFeedback()
        globalError = nil

        if !preserveScreenshot {
            releaseScreenshotContext()
        }
        if textChanged {
            sessionCache.removeAll()
            resetActionSlotStates()
            sourceText = trimmed
        }

        microDataItems = LocalMicroDataDetector.detect(in: trimmed)
        if !preserveScreenshot {
            detectedBarcodes = []
        }
        activePromptStyle = promptStyle
        sourceAttachments = attachments
        resetTempEditorState()
        activeAction = .translate

        let forcedSource = Defaults[.sourceLanguage]
        if forcedSource != "auto" {
            detectedLanguage = forcedSource
            detectionResult = nil
        } else {
            let threshold = Defaults[.detectionConfidenceThreshold]
            let hints = buildLanguageHints()
            let result = LanguageDetector.detectWithConfidence(
                trimmed, threshold: threshold, preferredSourceHints: hints
            )
            detectionResult = result
            detectedLanguage = result.language
        }

        if let overrideTargetLanguage, !overrideTargetLanguage.isEmpty {
            targetLanguage = overrideTargetLanguage
        } else {
            targetLanguage = resolveTargetLanguage(detected: detectedLanguage)
        }
        phase = .active

        comparisonProviderIDs = []
        let tierConfig = modelTierConfigProvider()
        let translationResolution = ModelTierRouter.resolve(
            tier: .translation,
            config: tierConfig,
            in: registry,
            requireLLM: false
        )
        translateFallbackNotice = translationResolution.fallbackNotice

        let providers: [any TranslationProvider]
        if let dedicated = translationResolution.provider, !translationResolution.didFallback {
            providers = [dedicated]
        } else {
            providers = registry.enabledSlots
        }
        primarySlotIDs = Set(providers.map(\.id))
        activeSlots = providers
        translationGeneration += 1
        guard !providers.isEmpty else {
            globalError = String(localized: "No providers enabled. Enable at least one in Settings.")
            return
        }

        providerStates = [:]
        for provider in providers {
            providerStates[provider.id] = registry.translatesAutomatically(provider) ? .waiting : .awaitingUser
        }

        for provider in providers where registry.translatesAutomatically(provider) {
            launchProvider(provider, text: trimmed, from: detectedLanguage, to: targetLanguage)
        }
    }

    /// Start an enabled provider that was left idle for on-demand translation.
    func translateProvider(_ provider: any TranslationProvider) {
        guard phase == .active,
              !sourceText.isEmpty,
              activeSlots.contains(where: { $0.id == provider.id }),
              providerStates[provider.id] == .awaitingUser
        else { return }

        providerStates[provider.id] = .waiting
        launchProvider(provider, text: sourceText, from: detectedLanguage, to: targetLanguage)
    }

    /// Retry a single provider that previously errored.
    func retryProvider(_ provider: any TranslationProvider) {
        guard phase == .active,
              !sourceText.isEmpty,
              providerStates[provider.id]?.isError == true
        else { return }
        activeTasks[provider.id]?.cancel()
        providerStates[provider.id] = .waiting
        launchProvider(provider, text: sourceText, from: detectedLanguage, to: targetLanguage)
    }

    @discardableResult
    func copyResult(atDisplayIndex index: Int) -> Bool {
        guard activeSlots.indices.contains(index) else { return false }
        return copyResult(forProviderID: activeSlots[index].id)
    }

    @discardableResult
    func copyResult(forProviderID providerID: String) -> Bool {
        guard let rawText = providerStates[providerID]?.copyableText else { return false }
        let resultText = MarkdownSupport.removingAttachmentPlaceholders(rawText)
        guard !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        ClipboardWriteCoordinator.suppressNextChange(matching: resultText)
        ocrPasteboard.clearContents()
        guard ocrPasteboard.setString(resultText, forType: .string) else { return false }
        showCopyFeedback(forProviderID: providerID)
        return true
    }

    /// Quick-copies the active action's result (`⌘C` when no text is selected, `⌘⇧C`, `⌘⇧N`, or top-bar Copy).
    /// Returns the copied string on success, or `nil` if nothing copyable is available.
    @discardableResult
    func copyActiveResult(preferSelection: Bool = false, cleanLineBreaks: Bool = false) -> String? {
        let raw: String?
        switch activeAction {
        case .translate:
            raw = activeSlots.lazy.compactMap { self.providerStates[$0.id]?.copyableText }.first
                .map { MarkdownSupport.removingAttachmentPlaceholders($0) }
        case .explain:
            raw = explainState.copyableText
        case .ask:
            if let latestAnswer = askTurns.reversed().compactMap({ $0.answer.copyableText }).first {
                raw = latestAnswer
            } else {
                raw = askSummaryState.copyableText
            }
        case .pureOCR:
            if preferSelection, !pureOCRSelectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                raw = pureOCRSelectedText
            } else {
                let text = pureOCRDisplayText
                raw = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            }
        }

        guard let text = raw else { return nil }
        let output = cleanLineBreaks ? TextLineBreakCleaner.clean(text) : text
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        ClipboardWriteCoordinator.suppressNextChange(matching: output)
        ocrPasteboard.clearContents()
        guard ocrPasteboard.setString(output, forType: .string) else { return nil }
        return output
    }

    /// Copies the currently retained screenshot image to the pasteboard (`📋 复制图`).
    @discardableResult
    func copyScreenshotToPasteboard() -> Bool {
        guard let image = capturedScreenshot?.makeNSImage() else { return false }
        ClipboardWriteCoordinator.beginInternalOperation()
        defer { ClipboardWriteCoordinator.endInternalOperation() }
        ocrPasteboard.clearContents()
        return ocrPasteboard.writeObjects([image])
    }

    func dismiss() {
        invalidatePendingAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        sessionCache.removeAll()
        phase = .idle
        activeAction = .translate
        isSourceCollapsed = false
        sourceText = ""
        sourceAttachments = [:]
        detectedLanguage = nil
        targetLanguage = ""
        providerStates = [:]
        globalError = nil
        detectionResult = nil
        activeSlots = []
        resetActionSlotStates()
        explainModelName = ""
        askInputMode = .ocrToLLM
        askModelName = ""
        askProviderOverrideID = nil
        pureOCRSelectedText = ""
        smartDecision = nil
        activePromptStyle = Self.promptStyle(forSingleLensID: Defaults[.popupToolbarConfig].effectiveDefaultLensID)
        microDataItems = []
        detectedBarcodes = []
        isLookupMode = false
        resetTempEditorState()
        isPinned = false
    }

    // MARK: - Computed Helpers

    var hasAnyResult: Bool {
        providerStates.values.contains { state in
            if case .completed = state { return true }
            return false
        }
    }

    var allFinished: Bool {
        guard !providerStates.isEmpty else { return true }
        return providerStates.values.allSatisfy { state in
            switch state {
            case .awaitingUser, .completed, .error: return true
            default: return false
            }
        }
    }

    // MARK: - Private Action Streaming Helpers

    func switchExplainTier(_ tier: ModelTier) {
        guard tier == .fast || tier == .advanced, explainTier != tier else { return }
        cancelExplainTask(settleState: true)
        explainTier = tier
        if activeAction == .explain, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            startExplain(forceRefresh: false)
        }
    }

    func switchAskTier(_ tier: ModelTier) {
        guard tier == .fast || tier == .advanced, askTier != tier || askProviderOverrideID != nil else { return }
        cancelAskTask(settleState: true)
        askTier = tier
        askProviderOverrideID = nil
        if activeAction == .ask {
            startAskSummary(forceRefresh: false)
        }
    }

    /// Candidates for concurrent one-click「+ 对比翻译」in the Translate slot.
    var comparisonCandidates: [any TranslationProvider] {
        ModelTierRouter.comparisonCandidates(in: registry, primarySlotIDs: primarySlotIDs)
    }

    /// Concurrently appends or removes a comparison translation provider without restarting primary slots.
    func toggleComparisonProvider(_ provider: any TranslationProvider) {
        guard phase == .active, activeAction == .translate else { return }
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if comparisonProviderIDs.contains(provider.id) {
            activeTasks[provider.id]?.cancel()
            activeTasks.removeValue(forKey: provider.id)
            comparisonProviderIDs.remove(provider.id)
            activeSlots.removeAll { $0.id == provider.id }
            providerStates.removeValue(forKey: provider.id)
            return
        }

        comparisonProviderIDs.insert(provider.id)
        if !activeSlots.contains(where: { $0.id == provider.id }) {
            activeSlots.append(provider)
        }
        providerStates[provider.id] = .waiting
        launchProvider(provider, text: trimmed, from: detectedLanguage, to: targetLanguage)
    }

    func resolveActionLLMResolution(tier: ModelTier, allowAskOverride: Bool) -> ModelTierResolution {
        if allowAskOverride, let overrideID = askProviderOverrideID {
            if let slot = registry.enabledSlots.first(where: { $0.id == overrideID && $0.isConfigured }) {
                return ModelTierResolution(provider: slot, resolvedTier: tier, didFallback: false, fallbackNotice: nil)
            }
            if let direct = registry.providers.first(where: { $0.id == overrideID && $0.isConfigured }) {
                return ModelTierResolution(provider: direct, resolvedTier: tier, didFallback: false, fallbackNotice: nil)
            }
        }
        return ModelTierRouter.resolve(
            tier: tier,
            config: modelTierConfigProvider(),
            in: registry,
            requireLLM: true
        )
    }

    func resolveAskVisionResolution() -> ModelTierResolution {
        if let overrideID = askProviderOverrideID {
            if let slot = registry.enabledSlots.first(where: { $0.id == overrideID && $0.isConfigured }) {
                return ModelTierResolution(provider: slot, resolvedTier: .vision, didFallback: false, fallbackNotice: nil)
            }
            if let direct = registry.providers.first(where: { $0.id == overrideID && $0.isConfigured }) {
                return ModelTierResolution(provider: direct, resolvedTier: .vision, didFallback: false, fallbackNotice: nil)
            }
        }
        return ModelTierRouter.resolveVision(
            config: modelTierConfigProvider(),
            in: registry,
            metadataService: metadataService
        )
    }

    func resolveActionLLMProvider(allowAskOverride: Bool) -> (any TranslationProvider)? {
        if allowAskOverride, askInputMode == .vlmDirect, capturedScreenshot != nil {
            return resolveAskVisionResolution().provider
        }
        let tier = allowAskOverride ? askTier : explainTier
        return resolveActionLLMResolution(tier: tier, allowAskOverride: allowAskOverride).provider
    }

    private static func formattedAskModelName(provider: any TranslationProvider, modelID: String) -> String {
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else { return provider.displayName }
        if provider.displayName.hasSuffix(" · \(trimmedModel)") || provider.displayName == trimmedModel {
            return provider.displayName
        }
        return "\(provider.displayName) · \(trimmedModel)"
    }

    private func streamIntoExplain(
        provider: any TranslationProvider,
        systemPrompt: String,
        userPrompt: String,
        cacheKey: SessionResultCache.Key,
        generation: Int
    ) async {
        defer {
            if explainGeneration == generation {
                explainTask = nil
                inFlightExplainKey = nil
            }
        }
        do {
            let result = try await runLLMStream(
                provider: provider,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                imagePayload: nil
            ) { [weak self] partial in
                guard let self, !Task.isCancelled, self.explainGeneration == generation else { return }
                self.explainState = .streaming(partial: partial)
            }
            guard !Task.isCancelled, explainGeneration == generation else { return }
            if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                explainState = .error(message: String(localized: "模型返回内容为空"))
            } else {
                sessionCache.store(result, for: cacheKey)
                explainState = .completed(text: result)
                recordHistory(
                    action: .explain,
                    sourceText: sourceText,
                    resultText: result,
                    modelLabel: provider.displayName
                )
            }
        } catch {
            guard !Task.isCancelled, explainGeneration == generation else { return }
            explainState = .error(message: error.localizedDescription)
        }
    }

    private func streamIntoAskSummary(
        provider: any TranslationProvider,
        systemPrompt: String,
        userPrompt: String,
        imagePayload: Data?,
        cacheKey: SessionResultCache.Key,
        generation: Int
    ) async {
        defer {
            if askGeneration == generation {
                askTask = nil
                inFlightAskSummaryKey = nil
            }
        }
        do {
            let result = try await runLLMStream(
                provider: provider,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                imagePayload: imagePayload
            ) { [weak self] partial in
                guard let self, !Task.isCancelled, self.askGeneration == generation else { return }
                self.askSummaryState = .streaming(partial: partial)
            }
            guard !Task.isCancelled, askGeneration == generation else { return }
            if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                askSummaryState = .error(message: String(localized: "模型返回内容为空"))
            } else {
                sessionCache.store(result, for: cacheKey)
                askSummaryState = .completed(text: result)
                recordHistory(
                    action: .ask,
                    sourceText: sourceText.isEmpty ? String(localized: "[截图原图]") : sourceText,
                    resultText: result,
                    modelLabel: provider.displayName
                )
            }
        } catch {
            guard !Task.isCancelled, askGeneration == generation else { return }
            askSummaryState = .error(message: error.localizedDescription)
        }
    }

    private func streamIntoAskTurn(
        turnID: UUID,
        provider: any TranslationProvider,
        systemPrompt: String,
        userPrompt: String,
        imagePayload: Data?,
        generation: Int
    ) async {
        defer {
            if askGeneration == generation {
                askTask = nil
                inFlightAskTurnID = nil
            }
        }
        do {
            let result = try await runLLMStream(
                provider: provider,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                imagePayload: imagePayload
            ) { [weak self] partial in
                guard let self, !Task.isCancelled, self.askGeneration == generation else { return }
                if let idx = self.askTurns.firstIndex(where: { $0.id == turnID }) {
                    self.askTurns[idx].answer = .streaming(partial: partial)
                }
            }
            guard !Task.isCancelled, askGeneration == generation else { return }
            if let idx = askTurns.firstIndex(where: { $0.id == turnID }) {
                if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    askTurns[idx].answer = .error(message: String(localized: "模型返回内容为空"))
                } else {
                    askTurns[idx].answer = .completed(text: result)
                    recordHistory(
                        action: .ask,
                        sourceText: askTurns[idx].question,
                        resultText: result,
                        modelLabel: provider.displayName
                    )
                }
            }
        } catch {
            guard !Task.isCancelled, askGeneration == generation else { return }
            if let idx = askTurns.firstIndex(where: { $0.id == turnID }) {
                askTurns[idx].answer = .error(message: error.localizedDescription)
            }
        }
    }

    private func runLLMStream(
        provider: any TranslationProvider,
        systemPrompt: String,
        userPrompt: String,
        imagePayload: Data?,
        onPartial: @MainActor (String) -> Void
    ) async throws -> String {
        let timeout: TimeInterval = imagePayload != nil ? 45 : 30
        return try await TranslationRequestContext.$systemPromptOverride.withValue(systemPrompt) {
            try await TranslationRequestContext.$userPromptOverride.withValue(userPrompt) {
                try await TranslationRequestContext.$imagePayload.withValue(imagePayload) {
                    try await TranslationRequestContext.$timeoutIntervalOverride.withValue(timeout) {
                        var accumulated = ""
                        for try await chunk in provider.translateStream(userPrompt, from: nil, to: "zh-Hans") {
                            guard !Task.isCancelled else { break }
                            accumulated += chunk
                            onPartial(accumulated)
                        }
                        return accumulated
                    }
                }
            }
        }
    }

    private func releaseScreenshotContext() {
        capturedScreenshot = nil
        ocrResult = nil
        fullOCRText = ""
        detectedBarcodes = []
        currentSourceKind = .selection
        pureOCRSelectedText = ""
        askInputMode = .ocrToLLM
        visionGuardState = nil
    }

    private func resetActionSlotStates() {
        explainState = .idle
        askSummaryState = .idle
        askTurns = []
        visionGuardState = nil
        inFlightExplainKey = nil
        lastExplainKey = nil
        inFlightAskSummaryKey = nil
        lastAskSummaryKey = nil
        inFlightAskTurnID = nil
        translateFallbackNotice = nil
        explainFallbackNotice = nil
        askFallbackNotice = nil
        explainPrivacyBadgeKind = .cloudLLM
        askPrivacyBadgeKind = .cloudLLM
        let defaultLensID = Defaults[.popupToolbarConfig].effectiveDefaultLensID
        activeOCRAction = nil
        selectedExplainLensIDs = [defaultLensID]
        activePromptStyle = Self.promptStyle(forSingleLensID: defaultLensID)
    }

    private func settleInterruptedExplainState() {
        if case let .streaming(partial) = explainState {
            let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            explainState = trimmed.isEmpty ? .idle : .completed(text: partial)
            if trimmed.isEmpty { lastExplainKey = nil }
        } else if case .loading = explainState {
            explainState = .idle
            lastExplainKey = nil
        }
    }

    private func settleInterruptedAskState() {
        if case let .streaming(partial) = askSummaryState {
            let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            askSummaryState = trimmed.isEmpty ? .idle : .completed(text: partial)
            if trimmed.isEmpty { lastAskSummaryKey = nil }
        } else if case .loading = askSummaryState {
            askSummaryState = .idle
            lastAskSummaryKey = nil
        }
        for idx in askTurns.indices {
            if case let .streaming(partial) = askTurns[idx].answer {
                let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                askTurns[idx].answer = trimmed.isEmpty ? .idle : .completed(text: partial)
            } else if case .loading = askTurns[idx].answer {
                askTurns[idx].answer = .idle
            }
        }
    }

    private func cancelExplainTask(settleState: Bool = true) {
        explainGeneration &+= 1
        explainTask?.cancel()
        explainTask = nil
        inFlightExplainKey = nil
        if settleState {
            settleInterruptedExplainState()
        }
    }

    private func cancelAskTask(settleState: Bool = true) {
        askGeneration &+= 1
        askTask?.cancel()
        askTask = nil
        inFlightAskSummaryKey = nil
        inFlightAskTurnID = nil
        if settleState {
            settleInterruptedAskState()
        }
    }

    private func cancelActionTasks() {
        cancelExplainTask(settleState: true)
        cancelAskTask(settleState: true)
    }

    // MARK: - Private Translate Helpers

    private func beginAction() -> Int {
        actionToken &+= 1
        return actionToken
    }

    private func invalidatePendingAction() {
        actionToken &+= 1
    }

    private func launchProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String
    ) {
        let isMarkdown = MarkdownSupport.looksLikeMarkdown(text)
        let sendsMarkdown = isMarkdown && provider.acceptsMarkdownInput
        let providerText = (isMarkdown && !provider.acceptsMarkdownInput) ? MarkdownSupport.plainText(from: text) : text
        guard !providerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            providerStates[provider.id] = .error(message: String(localized: "Nothing to translate after removing images."))
            return
        }
        let generation = translationGeneration
        let dictPromptOverride: String? = (activePromptStyle == .conciseDictionary && provider.acceptsMarkdownInput)
            ? ActionPromptTemplates.conciseDictionarySystemPrompt(targetLang: targetLang)
            : nil
        let task = Task {
            await TranslationRequestContext.$sourceIsMarkdown.withValue(sendsMarkdown) {
                await TranslationRequestContext.$systemPromptOverride.withValue(dictPromptOverride) {
                    await runProvider(
                        provider,
                        text: providerText,
                        from: sourceLang,
                        to: targetLang,
                        generation: generation
                    )
                }
            }
        }
        activeTasks[provider.id] = task
    }

    private func runProvider(
        _ provider: any TranslationProvider,
        text: String,
        from sourceLang: String?,
        to targetLang: String,
        generation: Int
    ) async {
        defer {
            if !Task.isCancelled, generation == translationGeneration {
                activeTasks.removeValue(forKey: provider.id)
            }
        }
        guard !Task.isCancelled, generation == translationGeneration else { return }
        providerStates[provider.id] = .translating

        do {
            var accumulated = ""
            for try await chunk in provider.translateStream(text, from: sourceLang, to: targetLang) {
                guard !Task.isCancelled, generation == translationGeneration else { return }
                accumulated += chunk
                providerStates[provider.id] = .streaming(partial: accumulated)
            }

            guard !Task.isCancelled, generation == translationGeneration else { return }

            if accumulated.isEmpty {
                providerStates[provider.id] = .error(message: String(localized: "Translation returned empty result"))
            } else {
                providerStates[provider.id] = .completed(text: accumulated)
                if recordedHistoryGeneration != generation {
                    recordedHistoryGeneration = generation
                    recordHistory(
                        action: .translate,
                        sourceText: sourceText,
                        resultText: accumulated,
                        sourceLang: sourceLang,
                        targetLang: targetLang,
                        modelLabel: provider.displayName
                    )
                }
            }
        } catch {
            guard !Task.isCancelled, generation == translationGeneration else { return }
            providerStates[provider.id] = .error(message: error.localizedDescription)
        }
    }

    private func cancelAll() {
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks.removeAll()
    }

    private func showCopyFeedback(forProviderID providerID: String) {
        copyFeedbackTask?.cancel()
        copiedProviderID = providerID
        copyFeedbackGeneration += 1

        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            guard self?.copiedProviderID == providerID else { return }
            self?.copiedProviderID = nil
            self?.copyFeedbackTask = nil
        }
    }

    private func clearCopyFeedback() {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copiedProviderID = nil
    }

    private func buildLanguageHints() -> [String: Double]? {
        let target = SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
        let source = Defaults[.sourceLanguage]

        var hints: [String: Double] = [:]

        if source != "auto" {
            hints[source] = 0.5
        }

        switch target {
        case let t where t.hasPrefix("zh"):
            hints["en", default: 0] += 0.2
            hints["ja", default: 0] += 0.1
            hints["ko", default: 0] += 0.05
        case "en":
            hints["zh-Hans", default: 0] += 0.2
            hints["ja", default: 0] += 0.1
            hints["ko", default: 0] += 0.05
            hints["fr", default: 0] += 0.05
            hints["de", default: 0] += 0.05
            hints["es", default: 0] += 0.05
        case "ja":
            hints["en", default: 0] += 0.2
            hints["zh-Hans", default: 0] += 0.1
        case "ko":
            hints["en", default: 0] += 0.2
            hints["zh-Hans", default: 0] += 0.1
            hints["ja", default: 0] += 0.05
        case "fr", "de", "es", "it", "pt-BR", "pl", "nl", "tr", "uk", "id", "sv":
            hints["en", default: 0] += 0.2
            hints["fr", default: 0] += 0.05
            hints["de", default: 0] += 0.05
            hints["es", default: 0] += 0.05
            hints["it", default: 0] += 0.05
            hints["pt-BR", default: 0] += 0.05
        case "ru":
            hints["en", default: 0] += 0.2
        case "ar":
            hints["en", default: 0] += 0.2
        default:
            break
        }

        hints.removeValue(forKey: target)
        return hints.isEmpty ? nil : hints
    }

    private func resolveTargetLanguage(detected: String?) -> String {
        SupportedLanguages.resolvedTarget(
            Defaults[.targetLanguage],
            detectedLanguage: detected,
            favoriteCodes: Defaults[.favoriteTargetLanguages]
        )
    }

    // MARK: - Local History (Phase 1.5 Module C)

    /// Reopens a persisted history record inside the main popup without re-calling remote providers.
    func restoreFromHistory(_ record: ActionHistoryRecord) {
        _ = beginAction()
        cancelAll()
        cancelActionTasks()
        clearCopyFeedback()
        releaseScreenshotContext()
        sessionCache.removeAll()

        globalError = nil
        smartDecision = nil
        activePromptStyle = Self.promptStyle(forSingleLensID: Defaults[.popupToolbarConfig].effectiveDefaultLensID)
        sourceAttachments = [:]
        providerStates = [:]
        activeSlots = []
        resetActionSlotStates()
        explainModelName = ""
        askModelName = ""
        askProviderOverrideID = nil
        isLookupMode = false
        resetTempEditorState()
        canReplaceSelection = false
        pureOCRSelectedText = ""
        isSourceCollapsed = false

        currentSourceKind = record.sourceKind
        sourceText = record.sourceText
        microDataItems = LocalMicroDataDetector.detect(in: record.sourceText)
        detectedBarcodes = []
        if let src = record.sourceLang {
            detectedLanguage = src
        }
        if let tgt = record.targetLang {
            targetLanguage = tgt
        }
        activeAction = record.action
        phase = .active
        translationGeneration += 1

        let trimmedSource = record.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch record.action {
        case .translate:
            let slotID = "history_restore"
            let label = record.modelLabel ?? String(localized: "历史记录")
            activeSlots = [HistoryRestoredProvider(id: slotID, displayName: label)]
            providerStates[slotID] = .completed(text: record.resultText)
        case .explain:
            explainState = .completed(text: record.resultText)
            if !trimmedSource.isEmpty,
               let provider = resolveActionLLMResolution(tier: explainTier, allowAskOverride: false).provider
            {
                let modelID = VisionCapabilityChecker.modelID(for: provider)
                explainModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
                explainPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: false)
                lastExplainKey = SessionResultCache.Key(
                    contentHash: SessionResultCache.contentHash(for: trimmedSource),
                    action: .explain,
                    modeOrLangPair: "explain:\(activePromptStyle.rawValue)",
                    modelID: modelID
                )
            }
        case .ask:
            askInputMode = .ocrToLLM
            askSummaryState = .completed(text: record.resultText)
            if !trimmedSource.isEmpty,
               let provider = resolveActionLLMResolution(tier: askTier, allowAskOverride: true).provider
            {
                let modelID = VisionCapabilityChecker.modelID(for: provider)
                askModelName = Self.formattedAskModelName(provider: provider, modelID: modelID)
                askPrivacyBadgeKind = PrivacyBadgeKind.forProvider(provider, isVLMDirect: false)
                lastAskSummaryKey = SessionResultCache.Key(
                    contentHash: SessionResultCache.contentHash(for: trimmedSource),
                    action: .ask,
                    modeOrLangPair: "ask:ocr-llm",
                    modelID: modelID
                )
            }
        case .pureOCR:
            ocrResult = OCRResult(
                text: record.resultText,
                engine: .appleVision,
                durationMs: 0
            )
            fullOCRText = record.resultText
            sourceText = record.resultText
        }
    }

    private func recordHistory(
        action: PopupActionSlot,
        sourceText: String,
        resultText: String,
        sourceLang: String? = nil,
        targetLang: String? = nil,
        modelLabel: String? = nil,
        ocrEngine: String? = nil
    ) {
        guard let historyStore else { return }
        let record = ActionHistoryRecord(
            sourceKind: currentSourceKind,
            action: action,
            sourceText: sourceText,
            resultText: resultText,
            sourceLang: sourceLang,
            targetLang: targetLang,
            modelLabel: modelLabel,
            ocrEngine: ocrEngine
        )
        historyStore.append(record)
    }

}

extension TranslationCoordinator.ProviderState {
    var copyableText: String? {
        switch self {
        case let .streaming(partial):
            partial
        case let .completed(text):
            text
        case .awaitingUser, .waiting, .translating, .error:
            nil
        }
    }

    var isError: Bool {
        if case .error = self { return true }
        return false
    }

}

private struct HistoryRestoredProvider: TranslationProvider {
    let id: String
    let displayName: String
    var iconSystemName: String { "clock.arrow.circlepath" }
    var supportsStreaming: Bool { false }
    var isAvailable: Bool { true }
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(EmptyView())
    }
}
