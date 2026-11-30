import AppKit
import Defaults
import KeyboardShortcuts
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    @Default(.isAutoDetectEnabled) private var isAutoDetectEnabled
    @Default(.textDetectionMode) private var textDetectionMode
    @Default(.triggerActivationMode) private var triggerActivationMode
    @Default(.showInDock) private var showInDock
    @Default(.popupDefaultWidth) private var popupDefaultWidth
    @Default(.popupDefaultHeight) private var popupDefaultHeight
    @Default(.popupFontSize) private var popupFontSize
    @Default(.popupFontName) private var popupFontName
    @Default(.renderMarkdownResults) private var renderMarkdownResults
    @Default(.captureRichText) private var captureRichText
    @Default(.pureOCRSilentCopy) private var pureOCRSilentCopy
    @Default(.smartModeEnabled) private var smartModeEnabled
    @Default(.smartModeForeignThreshold) private var smartModeForeignThreshold
    @Default(.smartModeUseAppContext) private var smartModeUseAppContext
    @Default(.historyMaxCount) private var historyMaxCount
    @Default(.historyPaused) private var historyPaused
    @Default(.ocrRoutingStrategy) private var ocrRoutingStrategy
    @Default(.ocrGatewayPreset) private var ocrGatewayPreset
    @Default(.ocrGatewayCustomURL) private var ocrGatewayCustomURL
    @State private var ocrGatewayToken: String = KeychainSecretStore.shared.secret(
        forKey: KeychainSecretStore.ocrGatewayTokenAccount,
        legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
    )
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

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var showRestartAlert = false
    @State private var availableFonts = NSFontManager.shared.availableFontFamilies

    var body: some View {
        Form {
            Section("Keyboard Shortcuts") {
                GlobalShortcutRecorder("Smart Translation:", name: .smartTranslation)
                Text("Smart Translation has no default shortcut. It uses selected content first, then the clipboard snapshot captured before selection lookup, and opens manual input when both are empty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                GlobalShortcutRecorder("Selection Translation:", name: .translateSelection)
                GlobalShortcutRecorder("Screenshot OCR:", name: .ocrScreenshot)
                GlobalShortcutRecorder("Silent OCR:", name: .silentOCR)
                GlobalShortcutRecorder("Manual Translation:", name: .inputTranslation)
                GlobalShortcutRecorder("Clipboard Translation:", name: .clipboardTranslation)

                LocalShortcutRecorder()
            }

            Section("General") {
                Picker("App Language:", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .onChange(of: appLanguage) { _, newValue in
                    if newValue == .system {
                        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                    } else {
                        UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
                    }
                    UserDefaults.standard.synchronize()
                    showRestartAlert = true
                }

                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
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
                    .onChange(of: showInDock) { _, newValue in
                        NSApp.setActivationPolicy(newValue ? .regular : .accessory)
                        if !newValue {
                            NSApp.activate()
                        }
                    }
            }

            Section("Menu Bar Icon") {
                Picker("Style:", selection: $menuBarIconStyle) {
                    Text("Filled").tag(MenuBarIconStyle.filled)
                    Text("Custom").tag(MenuBarIconStyle.custom)
                }
                .pickerStyle(.segmented)

                if menuBarIconStyle == .custom {
                    Picker("Source:", selection: $menuBarCustomIconSource) {
                        Text("SF Symbol").tag(MenuBarCustomIconSource.symbol)
                        Text("Upload").tag(MenuBarCustomIconSource.image)
                    }
                    .pickerStyle(.segmented)

                    switch menuBarCustomIconSource {
                    case .symbol:
                        menuBarSymbolControls
                    case .image:
                        menuBarCustomIconControls
                    }
                }
            }

            Section("Translation") {
                TargetLanguageSettingsView()

                Toggle("Show floating icon on text selection", isOn: $isAutoDetectEnabled)

                if isAutoDetectEnabled {
                    Picker("Floating Icon Activation:", selection: $triggerActivationMode) {
                        Text("单击翻译 · 悬停展开胶囊").tag(TriggerActivationMode.clickTranslateHoverExpand)
                        Text("Hover").tag(TriggerActivationMode.hover)
                        Text("Click").tag(TriggerActivationMode.click)
                    }

                    Picker("Text Detection Mode:", selection: $textDetectionMode) {
                        Text("Conservative").tag(TextDetectionMode.conservative)
                        Text("Standard").tag(TextDetectionMode.standard)
                        Text("Full").tag(TextDetectionMode.full)
                    }

                    Text(textDetectionModeDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Capture rich text and images", isOn: $captureRichText)
                Text("Copies the selection with ⌘C to keep formatting and images from apps like Word. LLM providers translate it as Markdown; other providers receive plain text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if captureRichText, textDetectionMode != .full {
                    Text("Selection capture needs the Full text detection mode. Clipboard translation is not affected.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle("纯 OCR 静默复制不弹窗", isOn: $pureOCRSilentCopy)
                Text("开启后，使用 ⌥S 或胶囊「纯OCR」识别到文字时将直接复制到剪贴板并弹出轻提示；若截图无文字，仍会弹出轻引导卡片供一键 VLM 直识原图。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("智能模式 (Smart Mode)") {
                Toggle("启用本地智能意图分流（< 5ms，零额外 AI 消耗）", isOn: $smartModeEnabled)
                Text("复用 ⌥S / ⌥D 与悬浮球单击：自动识别外语占比、代码/报错堆栈与纯图表截图，直接落入最合适的槽位（顶部 4 槽位随时可一键切换）。关闭后平滑回退原有行为。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if smartModeEnabled {
                    LabeledContent("外语占比触发翻译阈值：\(Int((smartModeForeignThreshold * 100).rounded()))%") {
                        Slider(value: $smartModeForeignThreshold, in: 0.60...0.95, step: 0.05)
                    }
                    Toggle("结合前台 App 上下文微调（IDE/终端偏向解释，阅读类偏向翻译）", isOn: $smartModeUseAppContext)
                }
            }

            Section("OCR 引擎路由（本地优先 / 自有网关）") {
                Picker("识别策略：", selection: $ocrRoutingStrategy) {
                    ForEach(OCRRoutingStrategy.allCases, id: \.self) { strategy in
                        Text(strategy.displayName).tag(strategy)
                    }
                }

                if ocrRoutingStrategy == .gatewayFirst {
                    Picker("网关预设：", selection: $ocrGatewayPreset) {
                        ForEach(OCRGatewayPreset.allCases, id: \.self) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    if ocrGatewayPreset == .custom {
                        TextField("网关 URL（支持 http:// 或 https://）：", text: $ocrGatewayCustomURL)
                            .textFieldStyle(.roundedBorder)
                    } else if let presetURL = ocrGatewayPreset.defaultEndpointURLString {
                        LabeledContent("接口地址：") {
                            Text(presetURL)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    SecureField("X-Gw-Token（安全存储于 Keychain）：", text: $ocrGatewayToken)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: ocrGatewayToken) { _, newValue in
                            KeychainSecretStore.shared.setSecret(
                                newValue,
                                forKey: KeychainSecretStore.ocrGatewayTokenAccount,
                                legacyDefaultsKey: KeychainSecretStore.ocrGatewayTokenAccount
                            )
                        }
                }

                Text("默认仅使用本机 Apple Vision（零网络外发）。切换「自有网关优先」后，若网关超时或返回错误将自动无缝回退至本地 Apple Vision 并给出轻提示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("历史记录") {
                Picker("本地最多保留条数：", selection: $historyMaxCount) {
                    ForEach(ActionHistoryStore.allowedLimits, id: \.self) { limit in
                        Text("\(limit) 条").tag(limit)
                    }
                }
                .onChange(of: historyMaxCount) { _, newValue in
                    ActionHistoryStore.shared.applyMaxCount(newValue)
                }

                Toggle("暂停记录历史（隐身模式）", isOn: $historyPaused)

                HStack {
                    Text("仅存纯文本于本机 Application Support，不存截图原图，自动跳过疑似 API Key / Token。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("清空历史", role: .destructive) {
                        ActionHistoryStore.shared.clearAll()
                    }
                    .controlSize(.small)
                }
            }

            Section("Language Detection") {
                Picker("Source Language:", selection: $sourceLanguage) {
                    Text("Auto Detect").tag("auto")
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }

                if sourceLanguage == "auto" {
                    LabeledContent("Detection Sensitivity: \(confidenceThreshold, specifier: "%.1f")") {
                        Slider(value: $confidenceThreshold, in: 0.1...0.8, step: 0.1)
                    }
                    Text("Lower = more aggressive detection (may be inaccurate); Higher = more conservative (may return unknown)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Popup Panel") {
                Toggle("Remember Last Popup Position", isOn: $popupRememberPosition)

                LabeledContent("Default Width: \(popupDefaultWidth)") {
                    Slider(
                        value: Binding(
                            get: { Double(popupDefaultWidth) },
                            set: { popupDefaultWidth = Int($0) }
                        ),
                        in: 280...800,
                        step: 10
                    )
                }

                LabeledContent("Default Height: \(popupDefaultHeight)") {
                    Slider(
                        value: Binding(
                            get: { Double(popupDefaultHeight) },
                            set: { popupDefaultHeight = Int($0) }
                        ),
                        in: 200...800,
                        step: 10
                    )
                }

                LabeledContent("Font Size: \(popupFontSize)") {
                    Slider(
                        value: Binding(
                            get: { Double(popupFontSize) },
                            set: { popupFontSize = Int($0) }
                        ),
                        in: 12...24,
                        step: 1
                    )
                }

                Picker("Font:", selection: $popupFontName) {
                    Text("System Default")
                        .tag("")
                    Divider()
                    ForEach(availableFonts, id: \.self) { family in
                        Text(family)
                            .font(.custom(family, size: 13))
                            .tag(family)
                    }
                }

                Toggle("Render Markdown in results", isOn: $renderMarkdownResults)
            }
        }
        .formStyle(.grouped)
        .padding()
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
    }

    @ViewBuilder
    private var menuBarSymbolControls: some View {
        let isValid = isValidSymbol(menuBarCustomSymbolName)
        let previewName = isValid ? menuBarCustomSymbolName : MenuBarIconCatalog.defaultSymbol

        // Preview + free-form name input in a single row so the user sees them together.
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.12))
                Image(systemName: previewName)
                    .font(.system(size: 16))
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
                .foregroundStyle(isValid ? .green : .orange)
                .help(isValid
                    ? String(localized: "Symbol exists on this system.")
                    : String(localized: "Symbol not found. Falling back to default."))
        }

        VStack(alignment: .leading, spacing: 8) {
            Text("Presets")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(menuBarCustomSymbolName == name
                                        ? Color.accentColor.opacity(0.25)
                                        : Color.secondary.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        menuBarCustomSymbolName == name
                                            ? Color.accentColor
                                            : Color.clear,
                                        lineWidth: 1.5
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
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func isValidSymbol(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    @ViewBuilder
    private var menuBarCustomIconControls: some View {
        let customIcon = MenuBarIconStore.loadCustomIcon(isTemplate: menuBarCustomIconIsTemplate)
        let hasCustomIcon = customIcon != nil

        LabeledContent("Image:") {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.12))
                    if let customIcon {
                        Image(nsImage: customIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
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
        }

        Toggle("Render as template (monochrome)", isOn: $menuBarCustomIconIsTemplate)

        Text("Template mode masks the image to the menu bar tint — recommended for monochrome icons so they adapt to light and dark menu bars. Turn it off only for full-color logos.")
            .font(.caption)
            .foregroundStyle(.secondary)

        Text("Requirements: PNG, JPG, SVG, PDF, TIFF, or ICNS, up to 2 MB. Recommended 36×36 px (18 pt @2x) with transparent background. For template mode, ship a monochrome image — black on transparent, alpha controls visibility.")
            .font(.caption)
            .foregroundStyle(.secondary)

        Text("Need inspiration? Browse free icons on [Iconify](https://icon-sets.iconify.design/?query=translate) — download an SVG or PNG and upload it here.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .tint(.accentColor)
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
