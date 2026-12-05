import AppKit
import Defaults
import SwiftUI

/// Root SwiftUI view inside the floating popup panel.
struct PopupView: View {
    let coordinator: TranslationCoordinator
    var onDismiss: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    var onShowCopyToast: ((String) -> Void)?
    var onShowQRCode: ((_ payload: String, _ subtitle: String) -> Void)?
    var onSuppressSelection: (() -> Void)?
    @State private var editableText: String = ""
    @State private var expandedProviders: Set<String> = []
    @State private var autoPlayedGeneration: Int = -1
    @State private var mountedActionSlots: Set<PopupActionSlot> = []
    @Environment(\.popupPanel) private var popupPanel
    @Environment(\.ttsCoordinator) private var ttsCoordinator
    @State private var sourceLang: String = Defaults[.sourceLanguage]
    @State private var targetLang: String = SupportedLanguages.resolvedTarget(
        Defaults[.targetLanguage],
        favoriteCodes: Defaults[.favoriteTargetLanguages]
    )
    @State private var inputHeight: CGFloat = CGFloat(Defaults[.popupInputHeight])
    @State private var resultLayout = PopupResultLayout()
    @State private var slotAreaHeight: CGFloat?
    @State private var slotLayouts: [PopupActionSlot: SlotMeasuredLayout] = [:]
    @State private var containerWidth: CGFloat = CGFloat(Defaults[.popupDefaultWidth])
    @State private var layoutBox = PopupLayoutBox(containerWidth: CGFloat(Defaults[.popupDefaultWidth]))
    var onResultLayoutChange: ((PopupResultLayout) -> Void)?
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @Default(.popupToolbarConfig) private var popupToolbarConfig

    private let inputMinHeight: CGFloat = 36
    private let contentHorizontalPadding: CGFloat = 14

    private var inputSixLineHeight: CGFloat {
        let editorLineHeight = NSFont.popup(name: fontName, size: CGFloat(fontSize)).lineHeight
        let hintLineHeight = NSFont.popup(name: fontName, size: max(CGFloat(fontSize - 4), 8)).lineHeight
        let footerHeight = max(hintLineHeight, 18)
        return ceil(editorLineHeight * 6 + footerHeight + 8)
    }

    private var maxInputHeight: CGFloat {
        // Reserve 150pt for top action bar + language bar + results, capping editor at six lines.
        let containerHeight = resultLayout.containerHeight ?? CGFloat(Defaults[.popupDefaultHeight])
        let availableHeight = max(containerHeight - 150, inputMinHeight)
        return max(inputMinHeight, min(inputSixLineHeight, availableHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch coordinator.phase {
            case .idle:
                EmptyView()

            case .active:
                if coordinator.isCodecWorkbenchMode {
                    codecWorkbenchActiveContent
                } else if coordinator.isTempEditorMode {
                    tempEditorActiveContent
                } else if coordinator.isLookupMode {
                    lookupActiveContent
                } else {
                    activeContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            GeometryReader { geo in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(containerHeight: geo.size.height)
                    )
                    .onChange(of: geo.size.width, initial: true) { _, newWidth in
                        if abs(newWidth - containerWidth) > 0.5 {
                            containerWidth = newWidth
                            layoutBox.containerWidth = newWidth
                        }
                    }
            }
        )
        .onPreferenceChange(PopupResultLayoutPreferenceKey.self) { layout in
            var merged = resultLayout
            if let height = layout.containerHeight { merged.containerHeight = height }
            if let height = layout.contentHeight { merged.contentHeight = height }
            if let height = layout.viewportHeight { merged.viewportHeight = height }
            guard merged != resultLayout else { return }
            resultLayout = merged
            if let h = merged.containerHeight,
               abs((layoutBox.containerHeight ?? -1) - h) > 0.5
            {
                layoutBox.containerHeight = h
            }
            clampInputHeightToAllowedRange()
            if coordinator.isLookupMode {
                onResultLayoutChange?(merged)
            } else {
                emitSlotLayoutIfReady(for: coordinator.activeAction)
            }
        }
        .overlay(alignment: .top) {
            if coordinator.isPinned {
                Rectangle()
                    .fill(LightThemeTokens.pinnedAccent)
                    .frame(height: LightThemeTokens.pinnedAccentHeight)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ResizeGripView(
                translationGeneration: coordinator.translationGeneration,
                onResizeEnd: reportResultLayout
            )
        }
        .lightGlassSurface(cornerRadius: 12)
        .onChange(of: coordinator.sourceText) { _, newValue in
            editableText = newValue
            if coordinator.activeAction == .translate,
               Defaults[.ttsAutoPlaySource],
               !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let tts = ttsCoordinator
            {
                let lang = coordinator.detectedLanguage ?? Defaults[.sourceLanguage]
                tts.speak(MarkdownSupport.speakableText(newValue), language: lang)
            }
        }
        .onChange(of: coordinator.targetLanguage) { _, newValue in
            targetLang = newValue
        }
        .onAppear {
            editableText = coordinator.sourceText
            sourceLang = Defaults[.sourceLanguage]
            targetLang = coordinator.targetLanguage
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
            clampInputHeightToAllowedRange()

            if coordinator.activeAction == .translate,
               Defaults[.ttsAutoPlaySource],
               !coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let tts = ttsCoordinator
            {
                let lang = coordinator.detectedLanguage ?? Defaults[.sourceLanguage]
                tts.speak(MarkdownSupport.speakableText(coordinator.sourceText), language: lang)
            }
        }
        .onChange(of: coordinator.translationGeneration) { _, _ in
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
            slotLayouts.removeAll()
        }
        .onChange(of: coordinator.copiedProviderID) { _, providerID in
            guard let providerID else { return }
            expandedProviders.insert(providerID)
        }
        .onChange(of: coordinator.providerStates) { _, newStates in
            handleAutoPlay(states: newStates)
        }
    }

    /// Deduplicates URL micro-data pills that are already surfaced in `DetectedBarcodeStripView`
    /// so QR-code screenshots never show duplicate link rows.
    private var visibleMicroDataItems: [LocalMicroDataItem] {
        guard !coordinator.detectedBarcodes.isEmpty else { return coordinator.microDataItems }
        var barcodeURLKeys = Set<String>()
        for barcode in coordinator.detectedBarcodes {
            if case let .url(url, decoded) = barcode {
                barcodeURLKeys.insert(url.absoluteString.lowercased())
                barcodeURLKeys.insert(decoded.lowercased())
            }
        }
        guard !barcodeURLKeys.isEmpty else { return coordinator.microDataItems }
        return coordinator.microDataItems.filter { item in
            if case let .url(raw, normalized) = item {
                return !barcodeURLKeys.contains(normalized.lowercased())
                    && !barcodeURLKeys.contains(raw.lowercased())
            }
            return true
        }
    }

    // MARK: - Phase 2.5 Lightweight Lookup Mode (`输入查词`)

    private static let lookupModes: [PopupActionSlot] = [.translate, .explain, .ask]

    private var isLookupEmpty: Bool {
        coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && coordinator.globalError == nil
            && coordinator.activeSlots.isEmpty
            && coordinator.explainState == .idle
            && coordinator.askSummaryState == .idle
            && coordinator.askTurns.isEmpty
    }

    private var isLookupTranslateLoading: Bool {
        guard coordinator.activeAction == .translate, !coordinator.activeSlots.isEmpty else { return false }
        let hasAnyText = coordinator.activeSlots.contains { slot in
            coordinator.providerStates[slot.id]?.copyableText != nil
        }
        let hasAnyLoading = coordinator.activeSlots.contains { slot in
            switch coordinator.providerStates[slot.id] {
            case .waiting, .translating: return true
            default: return false
            }
        }
        return !hasAnyText && hasAnyLoading
    }

    private var lookupTranslateErrorMessage: String? {
        guard coordinator.activeAction == .translate, !coordinator.activeSlots.isEmpty else { return nil }
        let hasAnyNonError = coordinator.activeSlots.contains { slot in
            guard let state = coordinator.providerStates[slot.id] else { return false }
            if case .error = state { return false }
            return true
        }
        guard !hasAnyNonError else { return nil }
        for slot in coordinator.activeSlots {
            if case let .error(message) = coordinator.providerStates[slot.id] {
                return message
            }
        }
        return nil
    }

    private var lookupPrimaryWordEntry: (entry: CompactWordEntry, providerName: String)? {
        guard coordinator.activeAction == .translate,
              CompactWordCardModel.isEligibleWordQuery(coordinator.sourceText)
        else { return nil }

        for slot in coordinator.activeSlots {
            if let text = coordinator.providerStates[slot.id]?.copyableText,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let entry = CompactWordCardModel.parse(headword: coordinator.sourceText, responseText: text)
                return (entry, slot.displayName)
            }
        }
        return nil
    }

    @ViewBuilder
    private var lookupActiveContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top compact 34pt input bar + mode / tier bar
            VStack(alignment: .leading, spacing: 8) {
                LookupInputBarView(
                    text: $editableText,
                    onSubmit: {
                        coordinator.submitLookupQuery(editableText)
                    },
                    onClear: {
                        coordinator.clearLookupQuery()
                    },
                    onDismiss: {
                        onDismiss?()
                    }
                )

                lookupModeAndTierBar
            }
            .padding(.horizontal, contentHorizontalPadding)
            .padding(.top, (coordinator.isPinned ? LightThemeTokens.pinnedAccentHeight : 0) + 10)
            .padding(.bottom, 8)

            Divider()

            if !isLookupEmpty && !visibleMicroDataItems.isEmpty {
                MicroDataCardView(items: visibleMicroDataItems) { toastMsg in
                    onShowCopyToast?(toastMsg)
                }
                Divider()
            }

            if let message = coordinator.globalError {
                lookupErrorView(message: message)
            } else if isLookupEmpty {
                lookupEmptyStateView
            } else {
                switch coordinator.activeAction {
                case .translate:
                    lookupTranslateBody
                case .explain:
                    explainSlotContent
                case .ask:
                    askSlotContent
                case .pureOCR:
                    lookupTranslateBody
                }
            }
        }
        .padding(.bottom, coordinator.activeAction == .ask ? 0 : 8)
    }

    private var lookupModeAndTierBar: some View {
        HStack(spacing: 6) {
            // Mode switch: 翻译 / 解释 / 询问
            HStack(spacing: 2) {
                ForEach(Self.lookupModes) { slot in
                    let isSelected = coordinator.activeAction == slot
                    Button {
                        let trimmedEditable = editableText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedSource = coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedEditable.isEmpty, trimmedEditable != trimmedSource {
                            coordinator.submitLookupQuery(trimmedEditable, slot: slot)
                        } else {
                            coordinator.selectAction(slot)
                        }
                    } label: {
                        Text(slot.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(isSelected ? LightThemeTokens.activePillBackground : Color.clear)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(isSelected ? LightThemeTokens.activePillBorder : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .background { InteractiveMarker() }
                }
            }
            .padding(2)
            .background(LightThemeTokens.subtleSurface, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )

            Spacer(minLength: 4)

            ModelTierToggleView(
                activeTier: coordinator.activeLookupTier,
                onSelect: { tier in
                    coordinator.switchLookupTier(tier)
                }
            )

            Button {
                coordinator.isPinned.toggle()
            } label: {
                Image(systemName: coordinator.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11))
                    .foregroundStyle(coordinator.isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "固定窗口 (⌘P)"))
            .background { InteractiveMarker() }

            Button {
                onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "偏好设置"))
            .background { InteractiveMarker() }
        }
        .focusEffectDisabled()
    }

    private var lookupEmptyStateView: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textTertiary)
            Text(String(localized: "Enter 查询 · ⇧Enter 换行 · ⌘L 聚焦 · Esc 关闭"))
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, contentHorizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lookupSkeletonLoadingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LightThemeTokens.cardBorder.opacity(0.85))
                .frame(width: 140, height: 14)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LightThemeTokens.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(LightThemeTokens.cardBorder.opacity(0.55))
                )
                .frame(maxWidth: .infinity)
                .frame(height: 12)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LightThemeTokens.cardBorder.opacity(0.45))
                .frame(width: 220, height: 12)
        }
        .padding(12)
        .lightCardSurface(cornerRadius: 8)
        .padding(.horizontal, contentHorizontalPadding)
        .padding(.vertical, 10)
    }

    private func lookupErrorView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(LightThemeTokens.errorText)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    coordinator.retryLookupQuery()
                } label: {
                    Label(String(localized: "重试"), systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }

                Button {
                    onOpenSettings?()
                } label: {
                    Label(String(localized: "偏好设置"), systemImage: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .lightCardSurface(cornerRadius: 8)
        .padding(.horizontal, contentHorizontalPadding)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var lookupTranslateBody: some View {
        if isLookupTranslateLoading {
            lookupSkeletonLoadingView
            Spacer(minLength: 0)
        } else if let err = lookupTranslateErrorMessage {
            lookupErrorView(message: err)
            Spacer(minLength: 0)
        } else if let wordResult = lookupPrimaryWordEntry {
            ScrollView {
                VStack(spacing: 6) {
                    CompactWordCardView(
                        entry: wordResult.entry,
                        providerName: wordResult.providerName,
                        onCopy: { _ in
                            onShowCopyToast?(String(localized: "已复制"))
                        },
                        onDeepExplain: {
                            coordinator.selectAction(.explain)
                        }
                    )

                    if !coordinator.comparisonCandidates.isEmpty {
                        ComparisonTranslateBarView(
                            candidates: coordinator.comparisonCandidates,
                            activeComparisonIDs: coordinator.comparisonProviderIDs,
                            onToggleProvider: { provider in
                                expandedProviders.insert(provider.id)
                                coordinator.toggleComparisonProvider(provider)
                            }
                        )
                        .padding(.top, 2)
                    }

                    // Show any additional comparison provider cards below the compact word card
                    ForEach(Array(coordinator.activeSlots.dropFirst()), id: \.id) { provider in
                        if let state = coordinator.providerStates[provider.id] {
                            ProviderResultCard(
                                provider: provider,
                                state: state,
                                targetLanguage: targetLang,
                                isExpanded: expandedBinding(for: provider.id),
                                isCopyFeedbackActive: coordinator.copiedProviderID == provider.id,
                                copyFeedbackGeneration: coordinator.copyFeedbackGeneration,
                                onCopy: {
                                    coordinator.copyResult(forProviderID: provider.id)
                                },
                                onTranslate: {
                                    coordinator.translateProvider(provider)
                                },
                                onRetry: {
                                    coordinator.retryProvider(provider)
                                },
                                attachments: coordinator.sourceAttachments
                            )
                        }
                    }
                }
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, PopupPanelMetrics.resizeGripHitSize)
                .refinedPopupScrollbar(bottomInset: PopupPanelMetrics.resizeGripHitSize)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: PopupResultLayoutPreferenceKey.self,
                            value: PopupResultLayout(contentHeight: geo.size.height)
                        )
                    }
                )
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(viewportHeight: geo.size.height)
                    )
                }
            )
            .frame(maxHeight: .infinity)
        } else {
            // Long sentence: smoothly fall back to standard ProviderResultCard list
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(coordinator.activeSlots, id: \.id) { provider in
                        if let state = coordinator.providerStates[provider.id] {
                            ProviderResultCard(
                                provider: provider,
                                state: state,
                                targetLanguage: targetLang,
                                isExpanded: expandedBinding(for: provider.id),
                                isCopyFeedbackActive: coordinator.copiedProviderID == provider.id,
                                copyFeedbackGeneration: coordinator.copyFeedbackGeneration,
                                onCopy: {
                                    coordinator.copyResult(forProviderID: provider.id)
                                },
                                onTranslate: {
                                    coordinator.translateProvider(provider)
                                },
                                onRetry: {
                                    coordinator.retryProvider(provider)
                                },
                                attachments: coordinator.sourceAttachments
                            )
                        }
                    }

                    if !coordinator.comparisonCandidates.isEmpty {
                        ComparisonTranslateBarView(
                            candidates: coordinator.comparisonCandidates,
                            activeComparisonIDs: coordinator.comparisonProviderIDs,
                            onToggleProvider: { provider in
                                expandedProviders.insert(provider.id)
                                coordinator.toggleComparisonProvider(provider)
                            }
                        )
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, PopupPanelMetrics.resizeGripHitSize)
                .refinedPopupScrollbar(bottomInset: PopupPanelMetrics.resizeGripHitSize)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: PopupResultLayoutPreferenceKey.self,
                            value: PopupResultLayout(contentHeight: geo.size.height)
                        )
                    }
                )
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(viewportHeight: geo.size.height)
                    )
                }
            )
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Lightweight Temporary Editor Mode

    private var tempEditorTextBinding: Binding<String> {
        Binding(
            get: { coordinator.tempEditorText },
            set: { coordinator.tempEditorText = $0 }
        )
    }

    private var tempEditorActiveContent: some View {
        TempEditorView(
            text: tempEditorTextBinding,
            isPinned: coordinator.isPinned,
            onTogglePin: {
                coordinator.isPinned.toggle()
            },
            onCopyAndClose: {
                if coordinator.copyTempEditorText() != nil {
                    onShowCopyToast?(String(localized: "已复制"))
                    onDismiss?()
                }
            },
            onSendToTranslate: {
                _ = coordinator.handoffTempEditorToTranslate()
            },
            onExit: {
                coordinator.exitTempEditorMode()
                onDismiss?()
            },
            onShowToast: { msg in
                onShowCopyToast?(msg)
            }
        )
    }

    // MARK: - Lightweight Offline Codec Workbench Mode

    private var codecWorkbenchInputBinding: Binding<String> {
        Binding(
            get: { coordinator.codecWorkbenchInput },
            set: { coordinator.codecWorkbenchInput = $0 }
        )
    }

    private var codecWorkbenchModeBinding: Binding<CodecWorkbenchMode> {
        Binding(
            get: { coordinator.codecWorkbenchMode },
            set: { coordinator.codecWorkbenchMode = $0 }
        )
    }

    private var codecWorkbenchActiveContent: some View {
        CodecWorkbenchView(
            inputText: codecWorkbenchInputBinding,
            selectedMode: codecWorkbenchModeBinding,
            isAutoDetected: coordinator.codecWorkbenchIsAutoDetected,
            initialFeatureHint: coordinator.codecWorkbenchFeatureHint,
            isPinned: coordinator.isPinned,
            isCloudAITarget: coordinator.isCodecAITargetCloudLLM,
            containerWidth: containerWidth,
            onTogglePin: {
                coordinator.isPinned.toggle()
            },
            onCopyResult: { outcome in
                coordinator.copyCodecWorkbenchResult(outcome) != nil
            },
            onShowQRCode: { payload, subtitle in
                onShowQRCode?(payload, subtitle)
            },
            onSendToAI: { text, mode, redactSensitive in
                _ = coordinator.handoffCodecWorkbenchToAI(
                    text: text,
                    mode: mode,
                    redactSensitive: redactSensitive
                )
            },
            onSuppressSelection: {
                onSuppressSelection?()
            },
            onExit: {
                coordinator.exitCodecWorkbenchMode()
                onDismiss?()
            }
        )
        .id(coordinator.codecWorkbenchSessionID)
    }

    // MARK: - Active Content

    @ViewBuilder
    private var activeContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Single-row 32pt configurable action bar (with split「解释 ▾」multi-lens & OCR quick tools)
            ActionSlotBarView(
                activeSlot: coordinator.activeAction,
                isPinned: coordinator.isPinned,
                containerWidth: containerWidth,
                toolbarConfig: popupToolbarConfig,
                selectedExplainLensIDs: coordinator.selectedExplainLensIDs,
                hasScreenshotContext: coordinator.capturedScreenshot != nil,
                isOCRSpecialActionActive: coordinator.activeOCRAction != nil,
                onSelectSlot: { slot in
                    coordinator.selectAction(slot)
                },
                onApplyExplainLenses: { lensIDs in
                    coordinator.applyExplainLenses(lensIDs, config: popupToolbarConfig)
                },
                onTriggerOCRAction: { ocrAction in
                    coordinator.triggerOCRSpecialAction(ocrAction)
                },
                onRecaptureOCR: {
                    performRecaptureOCR()
                },
                onOpenHistory: {
                    onOpenHistory?()
                },
                onTogglePin: {
                    coordinator.isPinned.toggle()
                },
                onOpenSettings: {
                    onOpenSettings?()
                }
            )
            .padding(.top, coordinator.isPinned ? LightThemeTokens.pinnedAccentHeight : 0)

            Divider()

            if !coordinator.detectedBarcodes.isEmpty {
                DetectedBarcodeStripView(items: coordinator.detectedBarcodes) { toastMsg in
                    onShowCopyToast?(toastMsg)
                }
                Divider()
            }

            if !visibleMicroDataItems.isEmpty {
                let isPureOCRSelectionScoped = coordinator.activeAction == .pureOCR
                    && !coordinator.pureOCRSelectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                MicroDataCardView(
                    items: visibleMicroDataItems,
                    isSelectionScoped: isPureOCRSelectionScoped
                ) { toastMsg in
                    onShowCopyToast?(toastMsg)
                }
                Divider()
            }

            if let message = coordinator.globalError {
                VStack(alignment: .leading, spacing: 10) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(LightThemeTokens.errorText)

                    if let settingsURL = permissionSettingsURL(forGlobalError: message) {
                        HStack(spacing: 8) {
                            Button("Open System Settings") {
                                NSWorkspace.shared.open(settingsURL)
                            }
                            .controlSize(.small)

                            DraggableAppTokenView(compact: true, showHint: false)
                        }
                        .background { InteractiveMarker() }

                        Text("Drag the app icon into the opened System Settings list (or click + to select manually)")
                            .font(.caption2)
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.vertical, contentHorizontalPadding)
                Spacer(minLength: 0)
            } else {
                ZStack {
                    ForEach(PopupActionSlot.allCases) { slot in
                        if mountedActionSlots.contains(slot) || coordinator.activeAction == slot {
                            let isActive = coordinator.activeAction == slot
                            KeepAliveVisibilityHost(isActive: isActive, updatesRootView: false) {
                                activeSlotContainer(for: slot)
                                    .environment(\.popupPanel, popupPanel)
                                    .environment(\.ttsCoordinator, ttsCoordinator)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                            .zIndex(isActive ? 1 : 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onChange(of: geo.size.height, initial: true) { _, newHeight in
                                guard abs((slotAreaHeight ?? -1) - newHeight) > 0.5 else { return }
                                slotAreaHeight = newHeight
                                emitSlotLayoutIfReady(for: coordinator.activeAction)
                            }
                    }
                }
                .onChange(of: coordinator.activeAction, initial: true) { oldSlot, newSlot in
                    mountedActionSlots.insert(newSlot)
                    if oldSlot == .pureOCR && newSlot != .pureOCR {
                        popupPanel?.dismissActivePopoverIfOpen()
                    }
                    emitSlotLayoutIfReady(for: newSlot)
                }
            }
        }
        .padding(.bottom, (coordinator.activeAction == .ask || coordinator.activeAction == .pureOCR) ? 0 : 8)
    }

    private func permissionSettingsURL(forGlobalError message: String) -> URL? {
        if message == String(localized: "Accessibility permission not granted. Open Settings to enable it.") {
            return PermissionManager.accessibilitySettingsURL
        }
        if message == String(localized: "Screen recording permission not granted. Open Settings to enable it.") {
            return PermissionManager.screenRecordingSettingsURL
        }
        return nil
    }

    private struct SlotMeasuredLayout: Equatable {
        var contentHeight: CGFloat
        var innerChromeHeight: CGFloat
    }

    private func recordSlotLayout(
        for slot: PopupActionSlot,
        contentHeight: CGFloat?,
        viewportHeight: CGFloat?,
        slotHeight: CGFloat?
    ) {
        guard let contentHeight, let viewportHeight, let slotHeight,
              viewportHeight > 0, slotHeight > 0
        else { return }
        let measured = SlotMeasuredLayout(
            contentHeight: contentHeight,
            innerChromeHeight: max(slotHeight - viewportHeight, 0)
        )
        if let existing = slotLayouts[slot],
           abs(existing.contentHeight - measured.contentHeight) <= 0.5,
           abs(existing.innerChromeHeight - measured.innerChromeHeight) <= 0.5
        {
            return
        }
        slotLayouts[slot] = measured
        guard coordinator.activeAction == slot else { return }
        emitSlotLayoutIfReady(for: slot)
    }

    private func emitSlotLayoutIfReady(for slot: PopupActionSlot) {
        guard !coordinator.isLookupMode,
              let measured = slotLayouts[slot],
              let containerHeight = layoutBox.containerHeight ?? resultLayout.containerHeight,
              let slotAreaHeight,
              containerHeight > 0, slotAreaHeight > 0
        else { return }
        let outerChromeHeight = max(containerHeight - slotAreaHeight, 0)
        let totalChromeHeight = outerChromeHeight + measured.innerChromeHeight
        let referenceContainer = max(containerHeight, totalChromeHeight + 1)
        let syntheticViewport = max(referenceContainer - totalChromeHeight, 1)
        let layout = PopupResultLayout(
            contentHeight: measured.contentHeight,
            viewportHeight: syntheticViewport,
            containerHeight: referenceContainer
        )
        onResultLayoutChange?(layout)
    }

    @ViewBuilder
    private func activeSlotContainer(for slot: PopupActionSlot) -> some View {
        switch slot {
        case .translate:
            TranslateSlotHostView(
                coordinator: coordinator,
                layoutBox: layoutBox,
                onDismiss: onDismiss,
                onShowCopyToast: onShowCopyToast,
                onLayoutChange: { contentHeight, viewportHeight, slotHeight in
                    recordSlotLayout(
                        for: .translate,
                        contentHeight: contentHeight,
                        viewportHeight: viewportHeight,
                        slotHeight: slotHeight
                    )
                }
            )

        case .explain:
            ExplainSlotHostView(
                coordinator: coordinator,
                onShowCopyToast: onShowCopyToast,
                onOpenSettings: onOpenSettings,
                onLayoutChange: { contentHeight, viewportHeight, slotHeight in
                    recordSlotLayout(
                        for: .explain,
                        contentHeight: contentHeight,
                        viewportHeight: viewportHeight,
                        slotHeight: slotHeight
                    )
                }
            )

        case .ask:
            AskSlotHostView(
                coordinator: coordinator,
                onShowCopyToast: onShowCopyToast,
                onOpenSettings: onOpenSettings,
                onLayoutChange: { contentHeight, viewportHeight, slotHeight in
                    recordSlotLayout(
                        for: .ask,
                        contentHeight: contentHeight,
                        viewportHeight: viewportHeight,
                        slotHeight: slotHeight
                    )
                }
            )

        case .pureOCR:
            PureOCRSlotHostView(
                coordinator: coordinator,
                layoutBox: layoutBox,
                onShowCopyToast: onShowCopyToast
            )
        }
    }

    // MARK: - Translate Slot

    @ViewBuilder
    private var translateSlotContent: some View {
        if !coordinator.isSourceCollapsed {
            SourceInputView(
                text: $editableText,
                sourceLanguage: coordinator.detectedLanguage ?? sourceLang,
                onSubmit: {
                    coordinator.translate(editableText)
                },
                onCopyAndClose: {
                    copySourceAndClose()
                },
                onSwapLanguages: {
                    swapLanguages()
                },
                onShowCopyToast: onShowCopyToast,
                onContentHeightChange: { preferredHeight in
                    expandInputHeightIfNeeded(for: preferredHeight)
                },
                containerWidth: containerWidth,
                attachments: coordinator.sourceAttachments
            )
            .frame(height: inputHeight)
            .padding(.horizontal, contentHorizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 4)

            DraggableDividerView(
                inputHeight: $inputHeight,
                minHeight: inputMinHeight,
                maxHeight: maxInputHeight,
                horizontalPadding: contentHorizontalPadding,
                onDragEnd: { Defaults[.popupInputHeight] = Int(inputHeight) }
            )
        }

        // Language bar (28pt, shown ONLY in Translate slot)
        HStack(spacing: 4) {
            LanguageBarView(
                sourceLanguage: $sourceLang,
                detectedLanguage: coordinator.detectedLanguage,
                detectionConfidence: coordinator.detectionResult?.confidence,
                targetLanguage: $targetLang,
                onSwap: {
                    swapLanguages()
                }
            )
            let metrics = coordinator.sourceMetrics
            if metrics.nonWhitespaceCount > 0 {
                let containerWidth = layoutBox.containerWidth > 0 ? layoutBox.containerWidth : CGFloat(Defaults[.popupDefaultWidth])
                if containerWidth >= 430 {
                    Text(metrics.compactBadge)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(metrics.detailedTooltip)
                } else if containerWidth >= 360 {
                    Text(String(localized: "\(metrics.characterCount)字"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(metrics.detailedTooltip)
                }
            }
        }
        .frame(height: 28)
        .padding(.horizontal, contentHorizontalPadding)
        .onChange(of: targetLang) { _, newValue in
            guard newValue != coordinator.targetLanguage else { return }
            Defaults[.targetLanguage] = newValue
            if !editableText.isEmpty {
                coordinator.translate(editableText)
            }
        }
        .onChange(of: sourceLang) { _, newValue in
            Defaults[.sourceLanguage] = newValue
            if !editableText.isEmpty {
                coordinator.translate(editableText)
            }
        }

        Divider()
            .padding(.horizontal, contentHorizontalPadding)

        // Provider results
        ScrollView {
            VStack(spacing: 6) {
                if let notice = coordinator.tierFallbackNotice, !notice.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                        Text(notice)
                            .font(.system(size: 10.5))
                    }
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LightThemeTokens.fallbackBannerBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                    )
                }

                ForEach(coordinator.activeSlots, id: \.id) { provider in
                    if let state = coordinator.providerStates[provider.id] {
                        ProviderResultCard(
                            provider: provider,
                            state: state,
                            targetLanguage: targetLang,
                            isExpanded: expandedBinding(for: provider.id),
                            isCopyFeedbackActive: coordinator.copiedProviderID == provider.id,
                            copyFeedbackGeneration: coordinator.copyFeedbackGeneration,
                            onCopy: {
                                coordinator.copyResult(forProviderID: provider.id)
                            },
                            onReplaceSelection: (coordinator.canReplaceSelection && !coordinator.isLookupMode) ? {
                                if case let .completed(translated) = state {
                                    let pasted = coordinator.replaceSelectionInFrontmostApp(with: translated) {
                                        onDismiss?()
                                    }
                                    if !pasted {
                                        onShowCopyToast?(String(localized: "已复制（授予辅助功能权限后可自动替换原文）"))
                                    }
                                }
                            } : nil,
                            onTranslate: {
                                coordinator.translateProvider(provider)
                            },
                            onRetry: {
                                coordinator.retryProvider(provider)
                            },
                            attachments: coordinator.sourceAttachments
                        )
                    }
                }

                if !coordinator.comparisonCandidates.isEmpty {
                    ComparisonTranslateBarView(
                        candidates: coordinator.comparisonCandidates,
                        activeComparisonIDs: coordinator.comparisonProviderIDs,
                        onToggleProvider: { provider in
                            expandedProviders.insert(provider.id)
                            coordinator.toggleComparisonProvider(provider)
                        }
                    )
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, contentHorizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, PopupPanelMetrics.resizeGripHitSize)
            .refinedPopupScrollbar(bottomInset: PopupPanelMetrics.resizeGripHitSize)
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .preference(
                            key: PopupResultLayoutPreferenceKey.self,
                            value: PopupResultLayout(contentHeight: geometry.size.height)
                        )
                }
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(viewportHeight: geometry.size.height)
                    )
            }
        }
    }

    // MARK: - Explain Slot

    @ViewBuilder
    private var explainSlotContent: some View {
        if !coordinator.isSourceCollapsed, !coordinator.sourceText.isEmpty {
            compactSourceStrip
            Divider()
                .padding(.horizontal, 12)
        }

        ExplainResultView(
            coordinator: coordinator,
            onCopy: {
                if coordinator.copyActiveResult() != nil {
                    onShowCopyToast?(String(localized: "已复制解释"))
                }
            },
            onOpenSettings: {
                onOpenSettings?()
            }
        )
    }

    // MARK: - Ask Slot

    @ViewBuilder
    private var askSlotContent: some View {
        if !coordinator.isSourceCollapsed,
           coordinator.askInputMode == .ocrToLLM,
           !coordinator.sourceText.isEmpty {
            compactSourceStrip
            Divider()
                .padding(.horizontal, 12)
        }

        AskResultView(
            coordinator: coordinator,
            onCopy: {
                if coordinator.copyActiveResult() != nil {
                    onShowCopyToast?(String(localized: "已复制回答"))
                }
            },
            onOpenSettings: {
                onOpenSettings?()
            },
            onShowCopyToast: onShowCopyToast
        )
    }

    // MARK: - Pure OCR Slot (Dedicated Light Popup)

    @ViewBuilder
    private var pureOCRSlotContent: some View {
        PureOCRView(
            coordinator: coordinator,
            containerWidth: containerWidth,
            onShowCopyToast: { message in
                onShowCopyToast?(message)
            }
        )
    }

    private func performRecaptureOCR() {
        Task { @MainActor in
            let outcome = await coordinator.performPureOCR()
            if case let .silentCopied(count) = outcome {
                onShowCopyToast?(String(localized: "已复制 \(count) 字"))
                onDismiss?()
            }
        }
    }

    private var compactSourceStrip: some View {
        PopupCompactSourceStrip(
            coordinator: coordinator,
            onShowCopyToast: onShowCopyToast
        )
    }

    // MARK: - Helpers

    private func reportResultLayout() {
        onResultLayoutChange?(resultLayout)
    }

    private func expandedBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedProviders.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    expandedProviders.insert(id)
                } else {
                    expandedProviders.remove(id)
                }
            }
        )
    }

    private func clampInputHeightToAllowedRange() {
        let clamped = min(max(inputHeight, inputMinHeight), maxInputHeight)
        guard clamped != inputHeight else { return }
        inputHeight = clamped
    }

    private func expandInputHeightIfNeeded(for preferredHeight: CGFloat) {
        let baseline = min(max(CGFloat(Defaults[.popupInputHeight]), inputMinHeight), maxInputHeight)
        let targetHeight = min(max(preferredHeight, baseline), maxInputHeight)
        guard abs(targetHeight - inputHeight) > 0.5 else { return }
        inputHeight = targetHeight
    }

    private func swapLanguages() {
        let effectiveSource = sourceLang == "auto"
        ? (coordinator.detectedLanguage ?? targetLang)
        : sourceLang
        guard effectiveSource != targetLang else { return }
        sourceLang = targetLang
        targetLang = effectiveSource
    }

    private func copySourceAndClose() {
        let source = MarkdownSupport.removingAttachmentPlaceholders(editableText)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ClipboardWriteCoordinator.suppressNextChange(matching: source)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(source, forType: .string) else { return }
        onDismiss?()
    }

    private func handleAutoPlay(states: [String: TranslationCoordinator.ProviderState]) {
        guard coordinator.activeAction == .translate,
              Defaults[.ttsAutoPlayTarget],
              let tts = ttsCoordinator,
              coordinator.translationGeneration != autoPlayedGeneration else { return }

        let preferredProvider = Defaults[.ttsAutoPlayTargetProvider]

        let completedText: String?
        if preferredProvider == "first" {
            completedText = coordinator.activeSlots
                .lazy
                .compactMap { provider -> String? in
                    if case .completed(let text) = states[provider.id] { return text }
                    return nil
                }
                .first
        } else {
            if case .completed(let text) = states[preferredProvider] {
                completedText = text
            } else {
                completedText = nil
            }
        }

        if let text = completedText {
            autoPlayedGeneration = coordinator.translationGeneration
            tts.speak(MarkdownSupport.speakableText(text), language: targetLang)
        }
    }
}

struct PopupResultLayoutPreferenceKey: PreferenceKey {
    static var defaultValue: PopupResultLayout { PopupResultLayout() }

    static func reduce(value: inout PopupResultLayout, nextValue: () -> PopupResultLayout) {
        let next = nextValue()
        if let height = next.contentHeight { value.contentHeight = height }
        if let height = next.viewportHeight { value.viewportHeight = height }
        if let height = next.containerHeight { value.containerHeight = height }
    }
}

// MARK: - Popup Layout Metrics

enum PopupPanelMetrics: Sendable {
    static let resizeGripVisualSize: CGFloat = 16
    static let resizeGripPadding: CGFloat = 4
    /// Total interactive hit box of `ResizeGripView` at the bottom-trailing corner (`24×24pt`).
    static let resizeGripHitSize: CGFloat = resizeGripVisualSize + resizeGripPadding * 2
}

// MARK: - Resize Grip

private struct ResizeGripView: View {
    let translationGeneration: Int
    let onResizeEnd: () -> Void
    @Environment(\.popupPanel) private var panel
    @State private var dragStartMouse: NSPoint?
    @State private var dragStartFrame: NSRect?
    @State private var isHovering = false

    var body: some View {
        Canvas { context, size in
            let lineCount = 3
            let spacing: CGFloat = 3.5
            let lineWidth: CGFloat = 1.25
            let inset: CGFloat = 2
            let strokeColor = isHovering
                ? LightThemeTokens.activePillText.opacity(0.85)
                : LightThemeTokens.textSecondary.opacity(0.62)

            for i in 0..<lineCount {
                let offset = CGFloat(i) * spacing
                let start = CGPoint(x: size.width - inset - CGFloat(lineCount - 1) * spacing + offset - 3, y: size.height - inset)
                let end = CGPoint(x: size.width - inset, y: size.height - inset - CGFloat(lineCount - 1) * spacing + offset - 3)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(path, with: .color(strokeColor), lineWidth: lineWidth)
            }
        }
        .frame(width: PopupPanelMetrics.resizeGripVisualSize, height: PopupPanelMetrics.resizeGripVisualSize)
        .padding(PopupPanelMetrics.resizeGripPadding)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let mouse = NSEvent.mouseLocation
                    if dragStartMouse == nil {
                        dragStartMouse = mouse
                        dragStartFrame = panel?.frame
                    }
                    guard let start = dragStartMouse,
                          let initial = dragStartFrame,
                          let panel else { return }

                    let deltaX = mouse.x - start.x
                    let deltaY = mouse.y - start.y
                    panel.isUserResizing = true

                    let visibleFrame = panel.visibleFrameForResize(referenceFrame: initial)
                    let newFrame = PopupPanelResizeGeometry.resizedFrame(
                        initialFrame: initial,
                        region: .bottomRight,
                        deltaX: deltaX,
                        deltaY: deltaY,
                        minSize: panel.minSize,
                        maxSize: panel.maxSize,
                        visibleFrame: visibleFrame
                    )
                    if abs(newFrame.origin.x - panel.frame.origin.x) > 0.5
                        || abs(newFrame.origin.y - panel.frame.origin.y) > 0.5
                    {
                        panel.suppressNextMoveSave += 1
                    }
                    panel.setFrame(newFrame, display: true)
                }
                .onEnded { _ in
                    if let panel {
                        if let initial = dragStartFrame {
                            panel.finishUserResize(region: .bottomRight, initialFrame: initial)
                        } else {
                            panel.isUserResizing = false
                            panel.suppressNextMoveSave = 0
                        }
                        if abs(panel.frame.height - (dragStartFrame?.height ?? panel.frame.height)) > 4 {
                            panel.manualResizeGeneration = translationGeneration
                        }
                        onResizeEnd()
                    }
                    dragStartMouse = nil
                    dragStartFrame = nil
                }
        )
        .onDisappear {
            if panel?.isUserResizing == true {
                panel?.suppressNextMoveSave = 0
            }
            panel?.isUserResizing = false
        }
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                PopupPanel.cursor(for: .bottomRight).set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .background { InteractiveMarker() }
    }
}

// MARK: - Draggable Divider

private struct DraggableDividerView: View {
    @Binding var inputHeight: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let horizontalPadding: CGFloat
    let onDragEnd: () -> Void

    @State private var dragStartMouse: CGFloat?
    @State private var dragStartHeight: CGFloat?
    @State private var isHovering = false

    var body: some View {
        Divider()
            .padding(.horizontal, horizontalPadding)
            .frame(height: 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in
                        let mouseY = NSEvent.mouseLocation.y
                        if dragStartMouse == nil {
                            dragStartMouse = mouseY
                            dragStartHeight = inputHeight
                        }
                        guard let startY = dragStartMouse, let startH = dragStartHeight else { return }
                        let delta = startY - mouseY
                        let newHeight = startH + delta
                        inputHeight = min(max(newHeight, minHeight), maxHeight)
                    }
                    .onEnded { _ in
                        dragStartMouse = nil
                        dragStartHeight = nil
                        onDragEnd()
                    }
            )
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isHovering {
                    NSCursor.pop()
                }
            }
            .background { InteractiveMarker() }
    }
}

// MARK: - Interactive Marker

final class InteractiveMarkerView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingType = .none
    }
}

struct InteractiveMarker: NSViewRepresentable {
    var identifier: String? = nil

    func makeNSView(context: Context) -> InteractiveMarkerView {
        let view = InteractiveMarkerView()
        if let identifier {
            view.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        return view
    }

    func updateNSView(_ nsView: InteractiveMarkerView, context: Context) {
        if let identifier {
            nsView.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
    }
}

// MARK: - Keep-Alive Slot Hosts (Zero RootView Reassignment Across Popup Tab Switches)

@MainActor @Observable
private final class PopupLayoutBox {
    var containerWidth: CGFloat
    var containerHeight: CGFloat?

    init(containerWidth: CGFloat, containerHeight: CGFloat? = nil) {
        self.containerWidth = containerWidth
        self.containerHeight = containerHeight
    }
}

enum PopupCompactSourceStripIdentifier {
    static let copyButton = "CompactSourceStripCopyButton"
}

struct PopupCompactSourceStrip: View {
    let coordinator: TranslationCoordinator
    var onShowCopyToast: ((String) -> Void)? = nil
    var onCopy: (() -> Bool)? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Text(coordinator.sourceText)
                .font(.system(size: 11.5))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            InlineCopyButton(
                variant: .compactIcon,
                helpText: String(localized: "复制原文"),
                isDisabled: coordinator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                identifier: PopupCompactSourceStripIdentifier.copyButton,
                toastMessage: String(localized: "已复制原文"),
                onShowCopyToast: onShowCopyToast,
                action: {
                    if let onCopy {
                        return onCopy()
                    }
                    return InlineCopyPasteboard.copy(coordinator.sourceText) != nil
                }
            )

            Button {
                coordinator.toggleSourceCollapsed()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help(String(localized: "折叠原文 (⌘E)"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct TranslateSlotHostView: View {
    let coordinator: TranslationCoordinator
    let layoutBox: PopupLayoutBox
    var onDismiss: (() -> Void)?
    var onShowCopyToast: ((String) -> Void)?
    let onLayoutChange: (CGFloat?, CGFloat?, CGFloat?) -> Void

    @State private var editableText: String = ""
    @State private var expandedProviders: Set<String> = []
    @State private var sourceLang: String = Defaults[.sourceLanguage]
    @State private var targetLang: String = SupportedLanguages.resolvedTarget(
        Defaults[.targetLanguage],
        favoriteCodes: Defaults[.favoriteTargetLanguages]
    )
    @State private var inputHeight: CGFloat = CGFloat(Defaults[.popupInputHeight])
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName
    @Default(.popupToolbarConfig) private var popupToolbarConfig

    private let inputMinHeight: CGFloat = 36
    private let contentHorizontalPadding: CGFloat = 14

    private var inputSixLineHeight: CGFloat {
        let editorLineHeight = NSFont.popup(name: fontName, size: CGFloat(fontSize)).lineHeight
        let hintLineHeight = NSFont.popup(name: fontName, size: max(CGFloat(fontSize - 4), 8)).lineHeight
        let footerHeight = max(hintLineHeight, 18)
        return ceil(editorLineHeight * 6 + footerHeight + 8)
    }

    private var maxInputHeight: CGFloat {
        let containerHeight = layoutBox.containerHeight ?? CGFloat(Defaults[.popupDefaultHeight])
        let availableHeight = max(containerHeight - 150, inputMinHeight)
        return max(inputMinHeight, min(inputSixLineHeight, availableHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !coordinator.isSourceCollapsed {
                SourceInputView(
                    text: $editableText,
                    sourceLanguage: coordinator.detectedLanguage ?? sourceLang,
                    onSubmit: {
                        coordinator.translate(editableText)
                    },
                    onCopyAndClose: {
                        copySourceAndClose()
                    },
                    onSwapLanguages: {
                        swapLanguages()
                    },
                    onShowCopyToast: onShowCopyToast,
                    onContentHeightChange: { preferredHeight in
                        expandInputHeightIfNeeded(for: preferredHeight)
                    },
                    containerWidth: layoutBox.containerWidth > 0 ? layoutBox.containerWidth : CGFloat(Defaults[.popupDefaultWidth]),
                    attachments: coordinator.sourceAttachments
                )
                .frame(height: inputHeight)
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 4)

                DraggableDividerView(
                    inputHeight: $inputHeight,
                    minHeight: inputMinHeight,
                    maxHeight: maxInputHeight,
                    horizontalPadding: contentHorizontalPadding,
                    onDragEnd: { Defaults[.popupInputHeight] = Int(inputHeight) }
                )
            }

            HStack(spacing: 4) {
                LanguageBarView(
                    sourceLanguage: $sourceLang,
                    detectedLanguage: coordinator.detectedLanguage,
                    detectionConfidence: coordinator.detectionResult?.confidence,
                    targetLanguage: $targetLang,
                    onSwap: {
                        swapLanguages()
                    }
                )
                let metrics = coordinator.sourceMetrics
                if metrics.nonWhitespaceCount > 0 {
                    let containerWidth = layoutBox.containerWidth > 0 ? layoutBox.containerWidth : CGFloat(Defaults[.popupDefaultWidth])
                    if containerWidth >= 430 {
                        Text(metrics.compactBadge)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .help(metrics.detailedTooltip)
                    } else if containerWidth >= 360 {
                        Text(String(localized: "\(metrics.characterCount)字"))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .help(metrics.detailedTooltip)
                    }
                }
            }
            .frame(height: 28)
            .padding(.horizontal, contentHorizontalPadding)
            .onChange(of: targetLang) { _, newValue in
                guard newValue != coordinator.targetLanguage else { return }
                Defaults[.targetLanguage] = newValue
                if !editableText.isEmpty {
                    coordinator.translate(editableText)
                }
            }
            .onChange(of: sourceLang) { _, newValue in
                Defaults[.sourceLanguage] = newValue
                if !editableText.isEmpty {
                    coordinator.translate(editableText)
                }
            }

            Divider()
                .padding(.horizontal, contentHorizontalPadding)

            ScrollView {
                VStack(spacing: 6) {
                    if let notice = coordinator.tierFallbackNotice, !notice.isEmpty {
                        HStack(spacing: 5) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 10))
                            Text(notice)
                                .font(.system(size: 10.5))
                        }
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LightThemeTokens.fallbackBannerBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                        )
                    }

                    ForEach(coordinator.activeSlots, id: \.id) { provider in
                        if let state = coordinator.providerStates[provider.id] {
                            ProviderResultCard(
                                provider: provider,
                                state: state,
                                targetLanguage: targetLang,
                                isExpanded: expandedBinding(for: provider.id),
                                isCopyFeedbackActive: coordinator.copiedProviderID == provider.id,
                                copyFeedbackGeneration: coordinator.copyFeedbackGeneration,
                                onCopy: {
                                    coordinator.copyResult(forProviderID: provider.id)
                                },
                                onReplaceSelection: (coordinator.canReplaceSelection && !coordinator.isLookupMode) ? {
                                    if case let .completed(translated) = state {
                                        let pasted = coordinator.replaceSelectionInFrontmostApp(with: translated) {
                                            onDismiss?()
                                        }
                                        if !pasted {
                                            onShowCopyToast?(String(localized: "已复制（授予辅助功能权限后可自动替换原文）"))
                                        }
                                    }
                                } : nil,
                                onTranslate: {
                                    coordinator.translateProvider(provider)
                                },
                                onRetry: {
                                    coordinator.retryProvider(provider)
                                },
                                attachments: coordinator.sourceAttachments
                            )
                        }
                    }

                    if !coordinator.comparisonCandidates.isEmpty {
                        ComparisonTranslateBarView(
                            candidates: coordinator.comparisonCandidates,
                            activeComparisonIDs: coordinator.comparisonProviderIDs,
                            onToggleProvider: { provider in
                                expandedProviders.insert(provider.id)
                                coordinator.toggleComparisonProvider(provider)
                            }
                        )
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, contentHorizontalPadding)
                .padding(.top, 6)
                .padding(.bottom, PopupPanelMetrics.resizeGripHitSize)
                .refinedPopupScrollbar(bottomInset: PopupPanelMetrics.resizeGripHitSize)
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: PopupResultLayoutPreferenceKey.self,
                                value: PopupResultLayout(contentHeight: geometry.size.height)
                            )
                    }
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .preference(
                            key: PopupResultLayoutPreferenceKey.self,
                            value: PopupResultLayout(viewportHeight: geometry.size.height)
                        )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(containerHeight: geometry.size.height)
                    )
            }
        }
        .onPreferenceChange(PopupResultLayoutPreferenceKey.self) { slotLayout in
            onLayoutChange(slotLayout.contentHeight, slotLayout.viewportHeight, slotLayout.containerHeight)
        }
        .onAppear {
            editableText = coordinator.sourceText
            sourceLang = Defaults[.sourceLanguage]
            targetLang = coordinator.targetLanguage
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
            clampInputHeightToAllowedRange()
        }
        .onChange(of: coordinator.sourceText) { _, newValue in
            editableText = newValue
        }
        .onChange(of: coordinator.targetLanguage) { _, newValue in
            targetLang = newValue
        }
        .onChange(of: coordinator.translationGeneration) { _, _ in
            expandedProviders = Set(coordinator.activeSlots.map(\.id))
        }
        .onChange(of: coordinator.copiedProviderID) { _, providerID in
            guard let providerID else { return }
            expandedProviders.insert(providerID)
        }
        .onChange(of: layoutBox.containerHeight) { _, _ in
            clampInputHeightToAllowedRange()
        }
    }

    private func expandedBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedProviders.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    expandedProviders.insert(id)
                } else {
                    expandedProviders.remove(id)
                }
            }
        )
    }

    private func clampInputHeightToAllowedRange() {
        let clamped = min(max(inputHeight, inputMinHeight), maxInputHeight)
        guard clamped != inputHeight else { return }
        inputHeight = clamped
    }

    private func expandInputHeightIfNeeded(for preferredHeight: CGFloat) {
        let baseline = min(max(CGFloat(Defaults[.popupInputHeight]), inputMinHeight), maxInputHeight)
        let targetHeight = min(max(preferredHeight, baseline), maxInputHeight)
        guard abs(targetHeight - inputHeight) > 0.5 else { return }
        inputHeight = targetHeight
    }

    private func swapLanguages() {
        let effectiveSource = sourceLang == "auto"
            ? (coordinator.detectedLanguage ?? targetLang)
            : sourceLang
        guard effectiveSource != targetLang else { return }
        sourceLang = targetLang
        targetLang = effectiveSource
    }

    private func copySourceAndClose() {
        let source = MarkdownSupport.removingAttachmentPlaceholders(editableText)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ClipboardWriteCoordinator.suppressNextChange(matching: source)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(source, forType: .string) else { return }
        onDismiss?()
    }
}

private struct ExplainSlotHostView: View {
    let coordinator: TranslationCoordinator
    var onShowCopyToast: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onLayoutChange: ((_ contentHeight: CGFloat?, _ viewportHeight: CGFloat?, _ slotHeight: CGFloat?) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !coordinator.isSourceCollapsed, !coordinator.sourceText.isEmpty {
                PopupCompactSourceStrip(
                    coordinator: coordinator,
                    onShowCopyToast: onShowCopyToast
                )
                Divider()
                    .padding(.horizontal, 12)
            }

            ExplainResultView(
                coordinator: coordinator,
                onCopy: {
                    if coordinator.copyActiveResult() != nil {
                        onShowCopyToast?(String(localized: "已复制解释"))
                    }
                },
                onOpenSettings: {
                    onOpenSettings?()
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(containerHeight: geometry.size.height)
                    )
            }
        }
        .onPreferenceChange(PopupResultLayoutPreferenceKey.self) { slotLayout in
            onLayoutChange?(slotLayout.contentHeight, slotLayout.viewportHeight, slotLayout.containerHeight)
        }
    }
}

private struct AskSlotHostView: View {
    let coordinator: TranslationCoordinator
    var onShowCopyToast: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onLayoutChange: ((_ contentHeight: CGFloat?, _ viewportHeight: CGFloat?, _ slotHeight: CGFloat?) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !coordinator.isSourceCollapsed,
               coordinator.askInputMode == .ocrToLLM,
               !coordinator.sourceText.isEmpty
            {
                PopupCompactSourceStrip(
                    coordinator: coordinator,
                    onShowCopyToast: onShowCopyToast
                )
                Divider()
                    .padding(.horizontal, 12)
            }

            AskResultView(
                coordinator: coordinator,
                onCopy: {
                    if coordinator.copyActiveResult() != nil {
                        onShowCopyToast?(String(localized: "已复制回答"))
                    }
                },
                onOpenSettings: {
                    onOpenSettings?()
                },
                onShowCopyToast: onShowCopyToast
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .preference(
                        key: PopupResultLayoutPreferenceKey.self,
                        value: PopupResultLayout(containerHeight: geometry.size.height)
                    )
            }
        }
        .onPreferenceChange(PopupResultLayoutPreferenceKey.self) { slotLayout in
            onLayoutChange?(slotLayout.contentHeight, slotLayout.viewportHeight, slotLayout.containerHeight)
        }
    }
}

private struct PureOCRSlotHostView: View {
    let coordinator: TranslationCoordinator
    let layoutBox: PopupLayoutBox
    var onShowCopyToast: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PureOCRView(
                coordinator: coordinator,
                containerWidth: layoutBox.containerWidth,
                onShowCopyToast: { message in
                    onShowCopyToast?(message)
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
