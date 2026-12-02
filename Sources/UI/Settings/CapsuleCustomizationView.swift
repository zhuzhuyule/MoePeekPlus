import Defaults
import SwiftUI

/// Pure, unit-testable state guard for editing `SearchEngineConfig` in Settings.
/// Guarantees invalid custom templates surface inline validation errors and NEVER
/// overwrite the last valid persisted configuration.
struct SearchEngineSettingsState: Equatable, Sendable {
    private(set) var persistedConfig: SearchEngineConfig
    var selectedKind: SearchEngineKind
    var customTemplateDraft: String
    private(set) var validationError: SearchTemplateValidationError?

    init(persistedConfig: SearchEngineConfig) {
        self.persistedConfig = persistedConfig
        self.selectedKind = persistedConfig.kind
        self.customTemplateDraft = persistedConfig.customTemplate
        self.validationError = nil
    }

    var inlineErrorMessage: String? {
        validationError?.errorMessage
    }

    /// Select a built-in preset or enter custom template editing mode.
    /// Returns the updated `SearchEngineConfig` to persist when a valid change occurred, or `nil`
    /// when staying on the last valid configuration pending a valid custom template.
    @discardableResult
    mutating func selectKind(_ kind: SearchEngineKind) -> SearchEngineConfig? {
        selectedKind = kind
        if kind != .custom {
            validationError = nil
            persistedConfig.kind = kind
            return persistedConfig
        }

        // Entering custom mode: validate existing draft; only persist if valid.
        let result = SearchEngineConfig.validateTemplate(customTemplateDraft)
        switch result {
        case .valid:
            validationError = nil
            persistedConfig.applyCustomTemplate(customTemplateDraft)
            return persistedConfig
        case let .invalid(error):
            validationError = error
            return nil
        }
    }

    /// Update the custom template draft. Persists ONLY when the candidate template is valid;
    /// invalid templates populate `validationError` and leave `persistedConfig` completely untouched.
    @discardableResult
    mutating func updateCustomTemplateDraft(_ draft: String) -> SearchEngineConfig? {
        customTemplateDraft = draft
        guard selectedKind == .custom else { return nil }

        var candidate = persistedConfig
        let result = candidate.applyCustomTemplate(draft)
        switch result {
        case .valid:
            validationError = nil
            persistedConfig = candidate
            return persistedConfig
        case let .invalid(error):
            validationError = error
            return nil
        }
    }
}

/// Preview context scenarios so users can inspect how the trailing smart button and「更多 ▾」menu
/// adapt in real time for URLs, paths, timestamps, colors, math, and plain text.
private enum SmartPreviewScenario: String, CaseIterable, Identifiable {
    case url
    case filePath
    case timestamp
    case color
    case math
    case currency
    case englishText
    case codeError
    case plainText

    var id: String { rawValue }

    var label: String {
        switch self {
        case .url: String(localized: "链接 URL")
        case .filePath: String(localized: "本地路径")
        case .timestamp: String(localized: "时间戳")
        case .color: String(localized: "色值")
        case .math: String(localized: "算式")
        case .currency: String(localized: "汇率")
        case .englishText: String(localized: "英文句子")
        case .codeError: String(localized: "代码报错")
        case .plainText: String(localized: "中文文本")
        }
    }

    var sampleText: String {
        switch self {
        case .url:
            "https://zh.wikipedia.org/wiki/%E4%BA%BA%E5%B7%A5%E6%99%BA%E8%83%BD?utm_source=share&utm_medium=social"
        case .filePath:
            "~/Projects/MoePeekPlus/README.md"
        case .timestamp:
            "1796141469"
        case .color:
            "#1D4ED8"
        case .math:
            "1280 * 0.85"
        case .currency:
            "$29.99"
        case .englishText:
            "This update streamlines the floating menu with crisp borders and smart language adaptation."
        case .codeError:
            "TypeError: Cannot read properties of undefined (reading 'token')"
        case .plainText:
            "选中任意段落文本\n支持二维码、智能筛选与去换行复制"
        }
    }
}

/// Settings tab「快捷交互」:
/// - Top live preview canvas (`#F8FAFC` + micro-dot grid) embedding real `TriggerCapsuleView(isPreview: true)`
///   AND live「更多智能操作」floating menu preview anchored below the trailing `▾` button
/// - Drag-reorderable 38pt fixed action list with minimum-1 guard & reset button
/// - Trailing smart dynamic slot &「更多 ▾」menu configuration + up to 3 custom actions
/// - Search engine selector (`%s` / `{query}` validation without overwriting last valid config)
/// - Menu bar right-click action & clipboard monitor opt-in switch
struct CapsuleCustomizationView: View {
    @Default(.capsuleActionConfig) private var capsuleConfig
    @Default(.smartCapsuleConfig) private var smartConfig
    @Default(.searchEngineConfig) private var persistedSearchConfig
    @Default(.menuBarRightClickAction) private var menuBarRightClickAction
    @Default(.clipboardMonitorEnabled) private var clipboardMonitorEnabled

    @State private var selectedMode: CapsuleActionMode = .selection
    @State private var previewScenario: SmartPreviewScenario = .url
    @State private var showMorePreview = true
    @State private var newCustomTitle = ""
    @State private var newCustomKind: CustomCapsuleActionKind = .openURL
    @State private var newCustomPayload = ""
    @State private var customActionError: String?
    @State private var searchState: SearchEngineSettingsState = SearchEngineSettingsState(
        persistedConfig: Defaults[.searchEngineConfig]
    )

    private var currentItems: [CapsuleActionItem] {
        capsuleConfig.actions(for: selectedMode)
    }

    private var enabledCount: Int {
        capsuleConfig.enabledActions(for: selectedMode).count
    }

    private var previewSmartResolution: SmartTrailingResolution {
        SmartTrailingResolver.resolve(for: previewScenario.sampleText, config: smartConfig)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewSection
                actionListSection
                smartTrailingSection
                searchEngineSection
                menuBarAndClipboardSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LightThemeTokens.subtleSurface)
        .onAppear {
            searchState = SearchEngineSettingsState(persistedConfig: persistedSearchConfig)
        }
    }

    // MARK: - Top Live Preview Canvas (Capsule + Live "More ▾" Popover Preview)

    private var previewSection: some View {
        let resolution = previewSmartResolution
        let showsMoreCard = showMorePreview && !resolution.moreItems.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "悬浮胶囊实时预览"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                Spacer()

                Picker("", selection: $selectedMode) {
                    Text(String(localized: "划词模式")).tag(CapsuleActionMode.selection)
                    Text(String(localized: "截图模式")).tag(CapsuleActionMode.screenshot)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
            }

            // Preview context switcher + "More ▾" preview toggle
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(SmartPreviewScenario.allCases) { scenario in
                            let isSelected = previewScenario == scenario
                            Button {
                                previewScenario = scenario
                            } label: {
                                Text(scenario.label)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        isSelected ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                                                lineWidth: 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !resolution.moreItems.isEmpty {
                    Toggle(String(localized: "展示「更多」窗"), isOn: $showMorePreview)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize()
                }
            }

            ZStack {
                microDotGridCanvas
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .trailing, spacing: 6) {
                        TriggerCapsuleView(
                            isPreview: true,
                            mode: selectedMode,
                            config: capsuleConfig,
                            smartResolution: resolution,
                            isMoreMenuOpen: showsMoreCard,
                            onToggleMoreMenu: {
                                showMorePreview.toggle()
                            }
                        )

                        if showsMoreCard {
                            SmartMoreMenuView(
                                resolution: resolution,
                                isPreview: true
                            )
                            .padding(.trailing, TriggerCapsuleMetrics.shadowPadding)
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 560)
                }
            }
            .frame(minHeight: showsMoreCard ? 360 : 116)
            .frame(maxWidth: .infinity)
            .background(LightThemeTokens.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )

            if TriggerCapsuleMetrics.shouldShowOverflowWarning(enabledCount: enabledCount) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(String(localized: "当前固定按钮已启用 \(enabledCount) 项，建议保持 5 项以内以获得更紧凑的悬浮胶囊体验。"))
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(LightThemeTokens.fallbackBannerText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LightThemeTokens.fallbackBannerBackground,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                )
            }
        }
    }

    private var microDotGridCanvas: some View {
        Canvas { context, size in
            let spacing: CGFloat = 14
            let dotSize: CGFloat = 1.4
            let dotColor = LightThemeTokens.toastBorder.opacity(0.55)
            var y: CGFloat = 7
            while y < size.height {
                var x: CGFloat = 7
                while x < size.width {
                    let rect = CGRect(x: x, y: y, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                    x += spacing
                }
                y += spacing
            }
        }
    }

    // MARK: - Reorderable Action List (38pt rows)

    private var actionListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(localized: "固定动作排序与开关（拖拽调整顺序）"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                Spacer()

                Button(String(localized: "恢复默认")) {
                    var updated = capsuleConfig
                    updated.reset(mode: selectedMode)
                    capsuleConfig = updated
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            List {
                ForEach(currentItems) { item in
                    let isLastEnabled = item.isEnabled && !capsuleConfig.canDisable(item.kind, in: selectedMode)
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .frame(width: 14)

                        Image(systemName: item.kind.iconSystemName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(
                                item.isEnabled ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary
                            )
                            .frame(width: 18)

                        Text(item.kind.displayTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(
                                item.isEnabled ? LightThemeTokens.textPrimary : LightThemeTokens.textSecondary
                            )

                        Spacer()

                        if isLastEnabled {
                            Text(String(localized: "至少保留 1 项"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }

                        Toggle("", isOn: toggleBinding(for: item.kind))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .disabled(isLastEnabled)
                    }
                    .frame(height: 38)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowBackground(LightThemeTokens.cardBackground)
                }
                .onMove { source, destination in
                    var updated = capsuleConfig
                    updated.move(in: selectedMode, fromOffsets: source, toOffset: destination)
                    capsuleConfig = updated
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: CGFloat(currentItems.count) * 38 + 6)
            .lightCardSurface(cornerRadius: 8)

            Text(String(localized: "快捷技巧：按住 Option (⌥) 点击「复制」可自动净链或去换行复制；按住 ⌥ 点击「搜索」自动加双引号精确检索。"))
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggleBinding(for kind: CapsuleActionKind) -> Binding<Bool> {
        Binding(
            get: { capsuleConfig.isEnabled(kind, in: selectedMode) },
            set: { newValue in
                var updated = capsuleConfig
                if updated.setEnabled(newValue, for: kind, in: selectedMode) {
                    capsuleConfig = updated
                }
            }
        )
    }

    // MARK: - Smart Trailing Slot & "More ▾" Menu Settings

    private var smartTrailingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(localized: "智能尾槽与「更多 ▾」动作"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                Spacer()
                Button(String(localized: "重置智能项")) {
                    smartConfig = .default
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "启用尾槽动态智能按钮"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Text(String(localized: "始终追加在胶囊最末位，不打乱固定按钮顺序；点击 ▾ 展开更多上下文操作"))
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    Spacer()
                    Toggle("", isOn: $smartConfig.isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }

                if smartConfig.isEnabled {
                    SettingsLightDivider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "普通文本也保留「更多 ▾」入口"))
                                .font(.system(size: 12))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text(String(localized: "即使未命中链接/时间戳等规则，也可一键生成二维码、去换行复制或调用自定义动作"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: $smartConfig.showMoreOnPlainText)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }

                    SettingsLightDivider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "「更多 ▾」智能语境筛选与排序"))
                                .font(.system(size: 12))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text(String(localized: "划选英文自动隐藏「译为英文」并置顶「译为中文」；划选报错置顶「代码诊断」；短词隐藏「提炼要点」"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: $smartConfig.enableSmartMenuAdaptation)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }

                    SettingsLightDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "上下文识别与「更多 ▾」工具项显隐"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                            smartFeatureToggle("打开链接 / 裸域名", icon: "safari", isOn: $smartConfig.enableOpenURL)
                            smartFeatureToggle("生成离线二维码", icon: "qrcode", isOn: $smartConfig.enableQRCode)
                            smartFeatureToggle("净链复制（去追踪参数）", icon: "sparkles", isOn: $smartConfig.enableCleanURL)
                            smartFeatureToggle("复制为 Markdown 链接", icon: "link.badge.plus", isOn: $smartConfig.enableMarkdownLink)
                            smartFeatureToggle("去换行纯文本复制", icon: "text.alignleft", isOn: $smartConfig.enableUnwrapLineBreaks)
                            smartFeatureToggle("中文 URL 编码 / 解码", icon: "character.textbox", isOn: $smartConfig.enableURLCodec)
                            smartFeatureToggle("访达定位本地路径", icon: "folder", isOn: $smartConfig.enableFilePath)
                            smartFeatureToggle("时间戳即时解析", icon: "clock", isOn: $smartConfig.enableTimestamp)
                            smartFeatureToggle("HEX 色值预览与转换", icon: "paintpalette", isOn: $smartConfig.enableColor)
                            smartFeatureToggle("数学算式即时求值", icon: "equal.circle", isOn: $smartConfig.enableMath)
                            smartFeatureToggle("JSON 格式化 / Base64", icon: "curlybraces", isOn: $smartConfig.enableJSONAndBase64)
                            smartFeatureToggle("汇率 / 常用单位换算", icon: "yensign.circle", isOn: $smartConfig.enableFXAndUnit)
                            smartFeatureToggle("JWT / Cron / Unicode / 命名", icon: "key.viewfinder", isOn: $smartConfig.enableDevTools)
                            smartFeatureToggle("敏感信息脱敏复制", icon: "eye.slash", isOn: $smartConfig.enableRedactedCopy)
                        }
                    }

                    SettingsLightDivider()

                    // Built-in quick translation & AI writing presets
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(String(localized: "内置快捷翻译与 AI 指令"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Spacer()
                            Text(String(localized: "弹出菜单上限 \(SmartTrailingResolver.maxMoreItems) 项 · 无滚动完整显示"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                            ForEach(BuiltInSmartServicePreset.allCases) { preset in
                                smartFeatureToggle(
                                    preset.title,
                                    icon: preset.iconSystemName,
                                    isOn: Binding(
                                        get: { smartConfig.isBuiltInServiceEnabled(preset) },
                                        set: { enabled in
                                            var updated = smartConfig
                                            updated.setBuiltInService(preset, enabled: enabled)
                                            smartConfig = updated
                                        }
                                    )
                                )
                            }
                        }
                    }

                    SettingsLightDivider()

                    // Custom actions inside "More ▾" (up to 3)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(String(localized: "「更多 ▾」自定义快捷动作（最多 \(SmartCapsuleConfig.maxCustomActions) 条）"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Spacer()
                            Text("\(smartConfig.customActions.count)/\(SmartCapsuleConfig.maxCustomActions)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }

                        if !smartConfig.customActions.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(smartConfig.customActions) { custom in
                                    HStack(spacing: 8) {
                                        Image(systemName: custom.iconSystemName)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(LightThemeTokens.activePillText)
                                            .frame(width: 16)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(custom.title)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(LightThemeTokens.textPrimary)
                                            Text(custom.payload)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(LightThemeTokens.textTertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        Toggle(
                                            "",
                                            isOn: Binding(
                                                get: { custom.isEnabled },
                                                set: { enabled in
                                                    if let idx = smartConfig.customActions.firstIndex(where: { $0.id == custom.id }) {
                                                        smartConfig.customActions[idx].isEnabled = enabled
                                                    }
                                                }
                                            )
                                        )
                                        .toggleStyle(.switch)
                                        .controlSize(.mini)
                                        .labelsHidden()

                                        Button {
                                            smartConfig.customActions.removeAll { $0.id == custom.id }
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 11))
                                                .foregroundStyle(LightThemeTokens.textSecondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(String(localized: "删除"))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }

                        if smartConfig.customActions.count < SmartCapsuleConfig.maxCustomActions {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    TextField(String(localized: "动作名称（如 Perplexity / 英文润色）"), text: $newCustomTitle)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12))

                                    Picker("", selection: $newCustomKind) {
                                        ForEach(CustomCapsuleActionKind.allCases, id: \.self) { kind in
                                            Text(kind.displayName).tag(kind)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 146)
                                }

                                HStack(spacing: 8) {
                                    TextField(
                                        newCustomKind == .openURL
                                            ? String(localized: "https://www.perplexity.ai/search?q=%s")
                                            : String(localized: "请将以上内容润色为简洁自然的专业英文"),
                                        text: $newCustomPayload
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: newCustomKind == .openURL ? .monospaced : .default))

                                    Button(String(localized: "添加")) {
                                        addCustomAction()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }

                                if let customActionError {
                                    Text(customActionError)
                                        .font(.system(size: 11))
                                        .foregroundStyle(LightThemeTokens.errorText)
                                }
                            }
                        }
                    }
                }
            }
            .padding(12)
            .lightCardSurface(cornerRadius: 8)
        }
    }

    private func smartFeatureToggle(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(isOn.wrappedValue ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(1)
            }
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
    }

    private func addCustomAction() {
        guard smartConfig.customActions.count < SmartCapsuleConfig.maxCustomActions else { return }
        let title = newCustomTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = newCustomPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            customActionError = String(localized: "请填写动作名称")
            return
        }
        guard !payload.isEmpty else {
            customActionError = newCustomKind == .openURL
                ? String(localized: "请填写包含 %s 的 http/https URL 模板")
                : String(localized: "请填写 AI 提示词指令")
            return
        }
        if newCustomKind == .openURL {
            if case let .invalid(err) = SearchEngineConfig.validateTemplate(payload) {
                customActionError = err.errorMessage
                return
            }
        }
        customActionError = nil
        smartConfig.customActions.append(
            CustomCapsuleAction(title: title, kind: newCustomKind, payload: payload, isEnabled: true)
        )
        newCustomTitle = ""
        newCustomPayload = ""
    }

    // MARK: - Search Engine Settings

    private var searchEngineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "胶囊默认浏览器搜索"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(String(localized: "搜索引擎"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    Spacer()

                    Picker(
                        "",
                        selection: Binding(
                            get: { searchState.selectedKind },
                            set: { newKind in
                                if let validConfig = searchState.selectKind(newKind) {
                                    persistedSearchConfig = validConfig
                                }
                            }
                        )
                    ) {
                        ForEach(SearchEngineKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                if searchState.selectedKind == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(
                            String(localized: "https://example.com/search?q=%s"),
                            text: Binding(
                                get: { searchState.customTemplateDraft },
                                set: { draft in
                                    if let validConfig = searchState.updateCustomTemplateDraft(draft) {
                                        persistedSearchConfig = validConfig
                                    }
                                }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                        if let errorMsg = searchState.inlineErrorMessage {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.system(size: 11))
                                Text(errorMsg)
                                    .font(.system(size: 11.5))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(LightThemeTokens.errorText)
                        } else {
                            Text(String(localized: "支持 %s 主占位符及 {query} 兼容别名，仅允许 http/https 协议。"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                    }
                } else {
                    Text(persistedSearchConfig.activeTemplate)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(12)
            .lightCardSurface(cornerRadius: 8)
        }
    }

    // MARK: - Menu Bar Right-Click & Clipboard Monitor

    private var menuBarAndClipboardSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "菜单栏与剪贴板交互"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "菜单栏右键动作"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Text(String(localized: "右键点击顶部菜单栏图标时零延迟直达，不弹出菜单"))
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }

                    Spacer()

                    Picker("", selection: $menuBarRightClickAction) {
                        ForEach(MenuBarRightClickAction.allCases) { action in
                            Text(action.displayName).tag(action)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 168)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "监听剪贴板自动翻译"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Text(String(localized: "默认关闭；开启后自动过滤密码管理器隐藏项、密钥凭证及应用内自复制"))
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }

                    Spacer()

                    Toggle("", isOn: $clipboardMonitorEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
            }
            .padding(12)
            .lightCardSurface(cornerRadius: 8)
        }
    }
}
