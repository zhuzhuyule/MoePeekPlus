import AppKit
import Defaults
import KeyboardShortcuts
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    var registry: TranslationProviderRegistry? = nil
    @Default(.isAutoDetectEnabled) private var isAutoDetectEnabled
    @Default(.textDetectionMode) private var textDetectionMode
    @Default(.triggerActivationMode) private var triggerActivationMode
    @Default(.showInDock) private var showInDock
    @Default(.popupDefaultWidth) private var popupDefaultWidth
    @Default(.popupDefaultHeight) private var popupDefaultHeight
    @Default(.popupFontSize) private var popupFontSize
    @Default(.renderMarkdownResults) private var renderMarkdownResults
    @Default(.captureRichText) private var captureRichText
    @Default(.pureOCRSilentCopy) private var pureOCRSilentCopy
    @Default(.screenshotOCRLandingMode) private var screenshotOCRLandingMode
    @Default(.smartModeEnabled) private var smartModeEnabled
    @Default(.smartModeForeignThreshold) private var smartModeForeignThreshold
    @Default(.smartModeUseAppContext) private var smartModeUseAppContext
    @Default(.historyMaxCount) private var historyMaxCount
    @Default(.historyPaused) private var historyPaused
    @Default(.ocrRoutingStrategy) private var ocrRoutingStrategy
    @Default(.ocrGatewayPreset) private var ocrGatewayPreset
    @Default(.ocrGatewayCustomURL) private var ocrGatewayCustomURL
    @Default(.modelRouteVision) private var modelRouteVision
    @Default(.customProviders) private var customProviders
    @State private var ocrGatewayToken: String = ""
    @State private var lastPersistedOCRToken: String = ""
    @State private var didLoadOCRToken = false
    @State private var ocrTokenPersistTask: Task<Void, Never>?
    @FocusState private var isOCRTokenFocused: Bool
    static let defaultOCRAdvancedExpanded = false
    @State private var isOCRAdvancedExpanded = GeneralSettingsView.defaultOCRAdvancedExpanded
    @Default(.popupRememberPosition) private var popupRememberPosition
    @Default(.sourceLanguage) private var sourceLanguage
    @Default(.detectionConfidenceThreshold) private var confidenceThreshold
    @Default(.appLanguage) private var appLanguage
    @Default(.menuBarIconStyle) private var menuBarIconStyle
    @Default(.menuBarCustomIconSource) private var menuBarCustomIconSource
    @Default(.menuBarCustomSymbolName) private var menuBarCustomSymbolName
    @Default(.menuBarCustomIconIsTemplate) private var menuBarCustomIconIsTemplate
    @Default(.menuBarCustomIconRevision) private var menuBarCustomIconRevision

    @State private var iconImportError: String?
    @State private var showingIconResetConfirm = false

    enum OCREngineSelection: String, CaseIterable, Identifiable, Sendable {
        case appleVision
        case vlmModel
        case custom

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .appleVision: String(localized: "Apple Vision（本机默认）")
            case .vlmModel: String(localized: "自定义视觉模型（VLM OCR）")
            case .custom: String(localized: "自定义 OCR 网关")
            }
        }

        static func resolve(strategy: OCRRoutingStrategy, preset _: OCRGatewayPreset) -> OCREngineSelection {
            switch strategy {
            case .appleVisionOnly:
                return .appleVision
            case .vlmFirst:
                return .vlmModel
            case .gatewayFirst:
                return .custom
            }
        }

        var routingTarget: (strategy: OCRRoutingStrategy, preset: OCRGatewayPreset?) {
            switch self {
            case .appleVision: (.appleVisionOnly, nil)
            case .vlmModel: (.vlmFirst, nil)
            case .custom: (.gatewayFirst, .custom)
            }
        }
    }

    private var ocrEngineSelectionBinding: Binding<OCREngineSelection> {
        Binding(
            get: {
                OCREngineSelection.resolve(strategy: ocrRoutingStrategy, preset: ocrGatewayPreset)
            },
            set: { selection in
                let target = selection.routingTarget
                if ocrRoutingStrategy != target.strategy {
                    ocrRoutingStrategy = target.strategy
                }
                if let preset = target.preset, ocrGatewayPreset != preset {
                    ocrGatewayPreset = preset
                }
            }
        )
    }

    private var textDetectionModeDescription: String {
        switch textDetectionMode {
        case .conservative:
            String(localized: "Uses Accessibility API only. Most compatible with remote desktops and virtual machines, but may not detect text in some apps.")
        case .standard:
            String(localized: "Uses Accessibility API + AppleScript (Safari). Covers most apps without simulating keystrokes.")
        case .full:
            String(localized: "Uses all detection methods including ⌘C simulation. Best coverage, but may interfere with remote desktop apps and keyboard shortcut recording.")
        }
    }

    @State private var launchAtLogin = false
    @State private var showRestartAlert = false

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection(String(localized: "Keyboard Shortcuts")) {
                GlobalShortcutRecorder("Smart Translation:", name: .smartTranslation)
                Text("Smart Translation has no default shortcut. It uses selected content first, then the clipboard snapshot captured before selection lookup, and opens manual input when both are empty.")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                SettingsLightDivider()
                GlobalShortcutRecorder("Selection Translation:", name: .translateSelection)
                GlobalShortcutRecorder("Screenshot OCR:", name: .ocrScreenshot)
                GlobalShortcutRecorder("Silent OCR:", name: .silentOCR)
                GlobalShortcutRecorder("Manual Translation:", name: .inputTranslation)
                GlobalShortcutRecorder("Clipboard Translation:", name: .clipboardTranslation)
                SettingsLightDivider()
                LocalShortcutRecorder()
            }

            SettingsLightSection(String(localized: "General")) {
                HStack(spacing: 12) {
                    Text("App Language:")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("App Language:", selection: $appLanguage) {
                        ForEach(AppLanguage.allCases, id: \.self) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .onChange(of: appLanguage) { _, newValue in
                        if newValue == .system {
                            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                        } else {
                            UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
                        }
                        UserDefaults.standard.synchronize()
                        showRestartAlert = true
                    }
                }

                SettingsLightDivider()

                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: launchAtLogin) { _, newValue in
                        let currentStatus = SMAppService.mainApp.status == .enabled
                        guard newValue != currentStatus else { return }
                        do {
                            if newValue {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = !newValue // Revert on failure
                        }
                    }

                Toggle("Show Dock icon", isOn: $showInDock)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: showInDock) { _, newValue in
                        NSApp.setActivationPolicy(newValue ? .regular : .accessory)
                        if !newValue {
                            NSApp.activate()
                        }
                    }
            }

            SettingsLightSection(String(localized: "Menu Bar Icon")) {
                HStack(spacing: 12) {
                    Text("Style:")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("Style:", selection: $menuBarIconStyle) {
                        Text("Filled").tag(MenuBarIconStyle.filled)
                        Text("Custom").tag(MenuBarIconStyle.custom)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)
                }

                if menuBarIconStyle == .custom {
                    HStack(spacing: 12) {
                        Text("Source:")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Picker("Source:", selection: $menuBarCustomIconSource) {
                            Text("SF Symbol").tag(MenuBarCustomIconSource.symbol)
                            Text("Upload").tag(MenuBarCustomIconSource.image)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 200)
                    }

                    switch menuBarCustomIconSource {
                    case .symbol:
                        menuBarSymbolControls
                    case .image:
                        menuBarCustomIconControls
                    }
                }
            }

            SettingsLightSection(String(localized: "Translation")) {
                TargetLanguageSettingsView()

                SettingsLightDivider()

                Toggle("Show floating icon on text selection", isOn: $isAutoDetectEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                if isAutoDetectEnabled {
                    HStack(spacing: 12) {
                        Text("Floating Icon Activation:")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Picker("Floating Icon Activation:", selection: $triggerActivationMode) {
                            Text("单击翻译 · 悬停展开胶囊").tag(TriggerActivationMode.clickTranslateHoverExpand)
                            Text("Hover").tag(TriggerActivationMode.hover)
                            Text("Click").tag(TriggerActivationMode.click)
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    HStack(spacing: 12) {
                        Text("Text Detection Mode:")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Picker("Text Detection Mode:", selection: $textDetectionMode) {
                            Text("Conservative").tag(TextDetectionMode.conservative)
                            Text("Standard").tag(TextDetectionMode.standard)
                            Text("Full").tag(TextDetectionMode.full)
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    Text(textDetectionModeDescription)
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }

                SettingsLightDivider()

                Toggle("Capture rich text and images", isOn: $captureRichText)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Text("Copies the selection with ⌘C to keep formatting and images from apps like Word. LLM providers translate it as Markdown; other providers receive plain text.")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                if captureRichText, textDetectionMode != .full {
                    Text("Selection capture needs the Full text detection mode. Clipboard translation is not affected.")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                }

                SettingsLightDivider()

                HStack(spacing: 12) {
                    Text("截图 OCR 默认动作")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("截图 OCR 默认动作：", selection: $screenshotOCRLandingMode) {
                        ForEach(ScreenshotOCRLandingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }
                Text("控制 ⌥S 截图识别文字后的默认落地页；识别到 Wi-Fi/OTP 二维码或无文字图片时仍优先保留安全/VLM 引导。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                SettingsLightDivider()

                Toggle("OCR 静默复制不弹窗", isOn: $pureOCRSilentCopy)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Text("开启后，使用 ⌥S 或胶囊「OCR」识别到文字时将直接复制到剪贴板并弹出轻提示；若截图无文字，仍会弹出轻引导卡片供一键 VLM 直识原图。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            }

            SettingsLightSection("智能模式 (Smart Mode)") {
                Toggle("启用本地智能意图分流（< 5ms，零额外 AI 消耗）", isOn: $smartModeEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Text("复用 ⌥S / ⌥D 与悬浮球单击：自动识别外语占比、代码/报错堆栈与纯图表截图，直接落入最合适的槽位（顶部 4 槽位随时可一键切换）。关闭后平滑回退原有行为。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                if smartModeEnabled {
                    SettingsLightDivider()

                    HStack(spacing: 12) {
                        Text("外语占比触发翻译阈值：\(Int((smartModeForeignThreshold * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Slider(
                            value: SettingsSliderBinding.doubleBinding(
                                $smartModeForeignThreshold,
                                in: 0.60...0.95,
                                step: 0.05
                            ),
                            in: 0.60...0.95,
                            step: 0.05
                        )
                    }

                    Toggle("结合前台 App 上下文微调（IDE/终端偏向解释，阅读类偏向翻译）", isOn: $smartModeUseAppContext)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            SettingsLightSection("OCR 引擎") {
                HStack(spacing: 12) {
                    Text("OCR 引擎选档")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("OCR 引擎选档：", selection: ocrEngineSelectionBinding) {
                        ForEach(OCREngineSelection.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                }

                switch ocrRoutingStrategy {
                case .gatewayFirst:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("自定义 Endpoint URL")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Spacer()
                            if !ocrGatewayCustomURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                PrivacyBadgeView(kind: PrivacyBadgeKind.forEndpointURL(ocrGatewayCustomURL))
                            }
                        }
                        TextField("http://127.0.0.1:8000/ocr 或 https://ocr.example.com/v1/ocr", text: $ocrGatewayCustomURL)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("网关 Token（Keychain）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        SecureField("Optional X-Gw-Token", text: $ocrGatewayToken)
                            .textFieldStyle(.roundedBorder)
                            .focused($isOCRTokenFocused)
                            .onSubmit { flushOCRTokenPersist() }
                            .onChange(of: ocrGatewayToken) { _, _ in
                                scheduleOCRTokenPersist()
                            }
                            .onChange(of: isOCRTokenFocused) { _, focused in
                                if !focused { flushOCRTokenPersist() }
                            }
                    }
                    .onDisappear {
                        flushOCRTokenPersist()
                    }

                    SettingsLightDivider()

                    DisclosureGroup(isExpanded: $isOCRAdvancedExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("支持接收 multipart/form-data（字段名 file）的任意自建 OCR 接口；若网关超时、未配置或返回错误，将自动无缝回退至本机 Apple Vision 并给出轻提示。")
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("高级设置")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    isOCRAdvancedExpanded.toggle()
                                }
                            }
                    }
                case .vlmFirst:
                    vlmOCRStatusView

                case .appleVisionOnly:
                    Text("当前仅使用本机 Apple Vision，截图零网络外发。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

            SettingsLightSection("历史记录") {
                HStack(spacing: 12) {
                    Text("本地最多保留条数")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("本地最多保留条数：", selection: $historyMaxCount) {
                        ForEach(ActionHistoryStore.allowedLimits, id: \.self) { limit in
                            Text("\(limit) 条").tag(limit)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    .onChange(of: historyMaxCount) { _, newValue in
                        ActionHistoryStore.shared.applyMaxCount(newValue)
                    }
                }

                Toggle("暂停记录历史（隐身模式）", isOn: $historyPaused)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                HStack {
                    Text("仅存纯文本于本机 Application Support，不存截图原图，自动跳过疑似 API Key / Token。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                    Spacer(minLength: 8)
                    Button("清空历史", role: .destructive) {
                        ActionHistoryStore.shared.clearAll()
                    }
                    .controlSize(.small)
                }
            }

            SettingsLightSection(String(localized: "Language Detection")) {
                HStack(spacing: 12) {
                    Text("Source Language:")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("Source Language:", selection: $sourceLanguage) {
                        Text("Auto Detect").tag("auto")
                        ForEach(SupportedLanguages.all, id: \.code) { code, name in
                            Text(name).tag(code)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }

                if sourceLanguage == "auto" {
                    HStack(spacing: 12) {
                        Text("Detection Sensitivity: \(confidenceThreshold, specifier: "%.1f")")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Slider(
                            value: SettingsSliderBinding.doubleBinding(
                                $confidenceThreshold,
                                in: 0.1...0.8,
                                step: 0.1
                            ),
                            in: 0.1...0.8,
                            step: 0.1
                        )
                    }
                    Text("Lower = more aggressive detection (may be inaccurate); Higher = more conservative (may return unknown)")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

            SettingsLightSection(String(localized: "Popup Panel")) {
                Toggle("Remember Last Popup Position", isOn: $popupRememberPosition)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                HStack(spacing: 12) {
                    Text("Default Width: \(popupDefaultWidth)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(width: 140, alignment: .leading)
                    Slider(
                        value: SettingsSliderBinding.intBinding(
                            $popupDefaultWidth,
                            in: 280...800,
                            step: 10
                        ),
                        in: 280...800,
                        step: 10
                    )
                }

                HStack(spacing: 12) {
                    Text("Default Height: \(popupDefaultHeight)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(width: 140, alignment: .leading)
                    Slider(
                        value: SettingsSliderBinding.intBinding(
                            $popupDefaultHeight,
                            in: 200...800,
                            step: 10
                        ),
                        in: 200...800,
                        step: 10
                    )
                }

                HStack(spacing: 12) {
                    Text("Font Size: \(popupFontSize)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(width: 140, alignment: .leading)
                    Slider(
                        value: SettingsSliderBinding.intBinding(
                            $popupFontSize,
                            in: 12...24,
                            step: 1
                        ),
                        in: 12...24,
                        step: 1
                    )
                }

                PopupFontPickerRow()

                Toggle("Render Markdown in results", isOn: $renderMarkdownResults)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .alert("App Language", isPresented: $showRestartAlert) {
            Button("Restart Now") { AppRelaunch.relaunch() }
            Button("Later", role: .cancel) { }
        } message: {
            Text("Changing language requires restarting the app.")
        }
        .alert(
            "Could not load icon",
            isPresented: Binding(
                get: { iconImportError != nil },
                set: { if !$0 { iconImportError = nil } }
            ),
            actions: { Button("OK", role: .cancel) { iconImportError = nil } },
            message: { Text(iconImportError ?? "") }
        )
        .confirmationDialog(
            "Remove custom menu bar icon?",
            isPresented: $showingIconResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                MenuBarIconStore.removeCustomIcon()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The uploaded image will be deleted. You can choose another image any time.")
        }
        .onAppear {
            if !didLoadOCRToken {
                let stored = KeychainSecretStore.shared.secret(
                    forKey: KeychainSecretStore.ocrGatewayTokenAccount,
                    legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
                )
                ocrGatewayToken = stored
                lastPersistedOCRToken = stored
                didLoadOCRToken = true
            }
            let isLaunchEnabled = SMAppService.mainApp.status == .enabled
            if launchAtLogin != isLaunchEnabled {
                launchAtLogin = isLaunchEnabled
            }
        }
        .onDisappear {
            flushOCRTokenPersist()
        }
    }

    @ViewBuilder
    private var vlmOCRStatusView: some View {
        let _ = modelRouteVision
        let _ = customProviders
        let resolvedProvider: (any TranslationProvider)? = {
            guard let registry else { return nil }
            return ModelTierRouter.resolveVision(
                config: ModelTierConfig.fromDefaults(),
                in: registry
            ).provider
        }()

        VStack(alignment: .leading, spacing: 6) {
            if let provider = resolvedProvider {
                let modelID = VisionCapabilityChecker.modelID(for: provider)
                let label = (!modelID.isEmpty && !provider.displayName.hasSuffix(" · \(modelID)") && provider.displayName != modelID)
                    ? "\(provider.displayName) · \(modelID)"
                    : provider.displayName
                let endpoint = PrivacyBadgeKind.endpointURL(for: provider)
                HStack(spacing: 8) {
                    Image(systemName: "eye.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(LightThemeTokens.activePillText)
                    Text("当前视觉模型：\(label)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    PrivacyBadgeView(kind: PrivacyBadgeKind.forOCREngine(.vlmModel, endpointURL: endpoint))
                }
                Text("将使用「视觉识图档」配置的 VLM 模型提取纯文字、表格与 LaTeX 公式（绝不调用本地 CLI）；若超时或失败，将自动无缝回退至本机 Apple Vision。")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
            } else {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .padding(.top, 1)
                    Text("尚未检测到可用的视觉模型。请在「服务商」为模型勾选「支持视觉识图（VLM）」，或在「模型分档 → 视觉识图档」配置独立接口；未配置时将自动回退至本机 Apple Vision。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(resolvedProvider != nil ? LightThemeTokens.subtleSurface : LightThemeTokens.fallbackBannerBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(resolvedProvider != nil ? LightThemeTokens.cardBorder : LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
        )
    }

    private func scheduleOCRTokenPersist() {
        ocrTokenPersistTask?.cancel()
        guard didLoadOCRToken, ocrGatewayToken != lastPersistedOCRToken else { return }
        let pending = ocrGatewayToken
        ocrTokenPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, pending != lastPersistedOCRToken else { return }
            lastPersistedOCRToken = pending
            KeychainSecretStore.shared.setSecret(
                pending,
                forKey: KeychainSecretStore.ocrGatewayTokenAccount,
                legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
            )
        }
    }

    private func flushOCRTokenPersist() {
        ocrTokenPersistTask?.cancel()
        ocrTokenPersistTask = nil
        guard didLoadOCRToken, ocrGatewayToken != lastPersistedOCRToken else { return }
        lastPersistedOCRToken = ocrGatewayToken
        KeychainSecretStore.shared.setSecret(
            ocrGatewayToken,
            forKey: KeychainSecretStore.ocrGatewayTokenAccount,
            legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
        )
    }

    @ViewBuilder
    private var menuBarSymbolControls: some View {
        let isValid = isValidSymbol(menuBarCustomSymbolName)
        let previewName = isValid ? menuBarCustomSymbolName : MenuBarIconCatalog.defaultSymbol

        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LightThemeTokens.subtleSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                Image(systemName: previewName)
                    .font(.system(size: 16))
                    .foregroundStyle(LightThemeTokens.textPrimary)
            }
            .frame(width: 32, height: 32)

            TextField(
                text: $menuBarCustomSymbolName,
                prompt: Text(verbatim: MenuBarIconCatalog.defaultSymbol)
            ) {
                EmptyView()
            }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .frame(maxWidth: .infinity)

            Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isValid ? LightThemeTokens.toastCheckmark : LightThemeTokens.fallbackBannerText)
                .help(isValid
                    ? String(localized: "Symbol exists on this system.")
                    : String(localized: "Symbol not found. Falling back to default."))
        }

        VStack(alignment: .leading, spacing: 8) {
            Text("Presets")
                .font(.caption)
                .foregroundStyle(LightThemeTokens.textSecondary)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6),
                spacing: 8
            ) {
                ForEach(MenuBarIconCatalog.presets, id: \.self) { name in
                    Button {
                        menuBarCustomSymbolName = name
                    } label: {
                        Image(systemName: name)
                            .font(.system(size: 15))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(menuBarCustomSymbolName == name
                                        ? LightThemeTokens.activePillBackground
                                        : LightThemeTokens.subtleSurface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        menuBarCustomSymbolName == name
                                            ? LightThemeTokens.activePillBorder
                                            : LightThemeTokens.cardBorder,
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(Text(verbatim: name))
                }
            }
        }

        Text("Tip: open the SF Symbols app from Apple to browse all available names, then paste one above. Names are case-sensitive.")
            .font(.system(size: 11))
            .foregroundStyle(LightThemeTokens.textSecondary)
    }

    private func isValidSymbol(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    @ViewBuilder
    private var menuBarCustomIconControls: some View {
        let customIcon = MenuBarIconStore.loadCustomIcon(isTemplate: menuBarCustomIconIsTemplate)
        let hasCustomIcon = customIcon != nil

        HStack(spacing: 12) {
            Text("Image:")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)

            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LightThemeTokens.subtleSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                if let customIcon {
                    Image(nsImage: customIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }
            .frame(width: 36, height: 36)

            Button("Choose Image…") { chooseCustomIcon() }
            if hasCustomIcon {
                Button("Reset", role: .destructive) {
                    showingIconResetConfirm = true
                }
            }
            Spacer(minLength: 0)
        }

        Toggle("Render as template (monochrome)", isOn: $menuBarCustomIconIsTemplate)
            .toggleStyle(.switch)
            .controlSize(.small)

        Text("Template mode masks the image to the menu bar tint — recommended for monochrome icons so they adapt to light and dark menu bars. Turn it off only for full-color logos.")
            .font(.system(size: 11))
            .foregroundStyle(LightThemeTokens.textSecondary)

        Text("Requirements: PNG, JPG, SVG, PDF, TIFF, or ICNS, up to 2 MB. Recommended 36×36 px (18 pt @2x) with transparent background. For template mode, ship a monochrome image — black on transparent, alpha controls visibility.")
            .font(.system(size: 11))
            .foregroundStyle(LightThemeTokens.textSecondary)

        Text("Need inspiration? Browse free icons on [Iconify](https://icon-sets.iconify.design/?query=translate) — download an SVG or PNG and upload it here.")
            .font(.system(size: 11))
            .foregroundStyle(LightThemeTokens.textSecondary)
            .tint(LightThemeTokens.activePillText)
    }

    private func chooseCustomIcon() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .png, .jpeg, .svg, .pdf, .tiff, .icns, UTType.image,
        ]
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MenuBarIconStore.importIcon(from: url)
        } catch {
            iconImportError = error.localizedDescription
        }
    }
}

/// Isolated subview for the 200+ item system font picker so unrelated `@Default` mutations
/// in `GeneralSettingsView` never trigger `AppKitPopUpAdaptor` full-menu rebuilds or
/// repeated `CTFontCopyDisplayName` lookups.
private struct PopupFontPickerRow: View {
    @Default(.popupFontName) private var popupFontName
    @State private var availableFonts: [String] = SystemFontFamilyCache.cached ?? []

    @MainActor
    private enum SystemFontFamilyCache {
        static var cached: [String]?

        static func loadIfNeeded() -> [String] {
            if let cached { return cached }
            let list = NSFontManager.shared.availableFontFamilies.sorted()
            cached = list
            return list
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("Font:")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
            Spacer()
            Picker(
                "Font:",
                selection: Binding(
                    get: { popupFontName },
                    set: { newValue in
                        if popupFontName != newValue {
                            popupFontName = newValue
                        }
                    }
                )
            ) {
                Text("System Default")
                    .tag("")
                if !popupFontName.isEmpty, !availableFonts.contains(popupFontName) {
                    Text(popupFontName)
                        .tag(popupFontName)
                }
                if !availableFonts.isEmpty {
                    Divider()
                    ForEach(availableFonts, id: \.self) { family in
                        Text(family)
                            .tag(family)
                    }
                }
            }
            .labelsHidden()
            .frame(width: 220)
        }
        .onAppear {
            if availableFonts.isEmpty {
                if let cached = SystemFontFamilyCache.cached {
                    availableFonts = cached
                } else {
                    Task { @MainActor in
                        await Task.yield()
                        let loaded = SystemFontFamilyCache.loadIfNeeded()
                        if availableFonts != loaded {
                            availableFonts = loaded
                        }
                    }
                }
            }
        }
    }
}
