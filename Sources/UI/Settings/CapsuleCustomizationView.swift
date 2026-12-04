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
        case .currency: String(localized: "价格/汇率")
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
    @Default(.triggerVisualTheme) private var triggerVisualTheme
    @Default(.radialWheelShowLabels) private var radialWheelShowLabels
    @Default(.smartCapsuleConfig) private var smartConfig
    @Default(.popupToolbarConfig) private var popupToolbarConfig
    @Default(.searchEngineConfig) private var persistedSearchConfig
    @Default(.menuBarRightClickAction) private var menuBarRightClickAction
    @Default(.clipboardMonitorEnabled) private var clipboardMonitorEnabled

    @State private var selectedMode: CapsuleActionMode = .selection
    @State private var previewScenario: SmartPreviewScenario = .url
    @State private var showMorePreview = true
    @State private var radialReplayToken = 0
    @State private var newCustomTitle = ""
    @State private var newCustomKind: CustomCapsuleActionKind = .openURL
    @State private var newCustomPayload = ""
    @State private var customActionError: String?
    @State private var newLensTitle = ""
    @State private var newLensInstruction = ""
    @State private var customLensError: String?
    @State private var searchState: SearchEngineSettingsState = SearchEngineSettingsState(
        persistedConfig: Defaults[.searchEngineConfig]
    )

    private var currentItems: [CapsuleActionItem] {
        capsuleConfig.actions(for: selectedMode, theme: triggerVisualTheme)
    }

    private var enabledCount: Int {
        capsuleConfig.enabledActions(for: selectedMode, theme: triggerVisualTheme).count
    }

    private var previewSmartResolution: SmartTrailingResolution {
        let context: TriggerCapsuleContext = selectedMode == .selection ? .selection : .screenshot
        let visibleActions = Set(
            TriggerCapsuleAction.actions(
                for: context,
                config: capsuleConfig,
                theme: triggerVisualTheme
            )
        )
        return SmartTrailingResolver.resolve(
            for: previewScenario.sampleText,
            config: smartConfig,
            visibleTriggerActions: visibleActions,
            defaultExplainLensID: popupToolbarConfig.effectiveDefaultLensID
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewSection
                actionListSection
                popupToolbarAndLensesSection
                smartTrailingSection
                searchEngineSection
                menuBarAndClipboardSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LightThemeTokens.subtleSurface)
        .onAppear {
            let nextState = SearchEngineSettingsState(persistedConfig: persistedSearchConfig)
            if searchState != nextState {
                searchState = nextState
            }
        }
        .onChange(of: triggerVisualTheme) { _, newTheme in
            if newTheme == .radialWheel {
                radialReplayToken += 1
            }
        }
        .onChange(of: selectedMode) { _, _ in
            if triggerVisualTheme == .radialWheel {
                radialReplayToken += 1
            }
        }
    }

    // MARK: - Top Live Preview Canvas (Capsule + Live "More ▾" Popover Preview)

    private var previewSection: some View {
        let resolution = previewSmartResolution
        let showsMoreCard = showMorePreview && !resolution.moreItems.isEmpty

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(
                    triggerVisualTheme == .radialWheel
                        ? String(localized: "悬浮转盘实时预览")
                        : String(localized: "悬浮胶囊实时预览")
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

                Spacer(minLength: 8)

                Picker("", selection: $triggerVisualTheme) {
                    ForEach(TriggerVisualTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 176)

                Picker("", selection: $selectedMode) {
                    Text(String(localized: "划词模式")).tag(CapsuleActionMode.selection)
                    Text(String(localized: "截图模式")).tag(CapsuleActionMode.screenshot)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 176)
            }

            if triggerVisualTheme == .radialWheel {
                HStack(spacing: 10) {
                    Text(String(localized: "中心球：悬停/左键翻译 · 右键跳转智能/更多并展开选项；外圈最多 7 格自选 + 固定 1 格自适应「智能/更多」（上限 8 项）。"))
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Toggle(String(localized: "显示外圈文字"), isOn: $radialWheelShowLabels)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize()
                }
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

                if triggerVisualTheme == .radialWheel {
                    ZStack {
                        RadialGradient(
                            colors: [
                                Color(red: 0.80, green: 0.89, blue: 1.0).opacity(0.42),
                                Color(red: 0.90, green: 0.94, blue: 0.99).opacity(0.24),
                                Color.clear,
                            ],
                            center: UnitPoint(x: 0.36, y: 0.44),
                            startRadius: 18,
                            endRadius: 210
                        )
                        RadialGradient(
                            colors: [
                                Color(red: 0.86, green: 0.85, blue: 1.0).opacity(0.28),
                                Color.clear,
                            ],
                            center: UnitPoint(x: 0.64, y: 0.60),
                            startRadius: 12,
                            endRadius: 170
                        )
                    }
                    .allowsHitTesting(false)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    Group {
                        if triggerVisualTheme == .radialWheel {
                            HStack(alignment: .center, spacing: 14) {
                                TriggerCapsuleView(
                                    isPreview: true,
                                    mode: selectedMode,
                                    config: capsuleConfig,
                                    smartResolution: resolution,
                                    visualTheme: .radialWheel,
                                    showRadialLabels: radialWheelShowLabels,
                                    isMoreMenuOpen: showsMoreCard,
                                    replayTrigger: radialReplayToken,
                                    onToggleMoreMenu: {
                                        showMorePreview.toggle()
                                    }
                                )

                                if showsMoreCard {
                                    SmartMoreMenuView(
                                        resolution: resolution,
                                        isPreview: true
                                    )
                                }
                            }
                        } else {
                            VStack(alignment: .trailing, spacing: 6) {
                                TriggerCapsuleView(
                                    isPreview: true,
                                    mode: selectedMode,
                                    config: capsuleConfig,
                                    smartResolution: resolution,
                                    visualTheme: .capsule,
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
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 560)
                }
            }
            .overlay(alignment: .topTrailing) {
                if triggerVisualTheme == .radialWheel {
                    Button {
                        radialReplayToken += 1
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(String(localized: "重播动效"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(LightThemeTokens.cardBackground.opacity(0.92), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help(String(localized: "重播顺时针扫入动效"))
                }
            }
            .frame(minHeight: showsMoreCard ? 360 : (triggerVisualTheme == .radialWheel ? 264 : 116))
            .frame(maxWidth: .infinity)
            .background(LightThemeTokens.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )

            if triggerVisualTheme == .capsule, TriggerCapsuleMetrics.shouldShowOverflowWarning(enabledCount: enabledCount) {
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
        let firstEnabledKind = currentItems.first(where: \.isEnabled)?.kind
        let isRadialCapReached = triggerVisualTheme == .radialWheel
            && enabledCount >= CapsuleActionConfig.maxRadialUserActions
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(
                    triggerVisualTheme == .radialWheel
                        ? String(localized: "转盘动作排序与开关（拖拽调整顺序，顺时针排布）")
                        : String(localized: "固定动作排序与开关（拖拽调整顺序）")
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)

                Spacer()

                Button(String(localized: "恢复默认")) {
                    var updated = capsuleConfig
                    updated.reset(mode: selectedMode, theme: triggerVisualTheme)
                    capsuleConfig = updated
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if triggerVisualTheme == .radialWheel {
                HStack(spacing: 8) {
                    Text(
                        String(
                            localized: "已启用 \(enabledCount)/\(CapsuleActionConfig.maxRadialUserActions)（+ 固定 1 格智能/更多 = 共 \(enabledCount + 1) 格，上限 8 项）"
                        )
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 0.75)
                    )

                    if isRadialCapReached {
                        HStack(spacing: 4) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11, weight: .medium))
                            Text(String(localized: "转盘自选区上限 7 格，取消任一项即可替换"))
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .foregroundStyle(LightThemeTokens.textSecondary)
                    }

                    Spacer(minLength: 0)
                }
            }

            VStack(spacing: 0) {
                List {
                    ForEach(currentItems) { item in
                        let isLastEnabled = item.isEnabled && !capsuleConfig.canDisable(
                            item.kind,
                            in: selectedMode,
                            theme: triggerVisualTheme
                        )
                        let isBlockedByRadialCap = triggerVisualTheme == .radialWheel
                            && !item.isEnabled
                            && !capsuleConfig.canEnable(
                                item.kind,
                                in: selectedMode,
                                theme: .radialWheel
                            )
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

                            if triggerVisualTheme == .radialWheel && item.kind == firstEnabledKind {
                                Text(String(localized: "正下方 · 第 1 格"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(LightThemeTokens.activePillText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 0.75)
                                    )
                            }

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
                                .disabled(isLastEnabled || isBlockedByRadialCap)
                        }
                        .frame(height: 38)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowBackground(LightThemeTokens.cardBackground)
                    }
                    .onMove { source, destination in
                        var updated = capsuleConfig
                        updated.move(
                            in: selectedMode,
                            theme: triggerVisualTheme,
                            fromOffsets: source,
                            toOffset: destination
                        )
                        capsuleConfig = updated
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .frame(height: CGFloat(currentItems.count) * 38 + 6)

                if triggerVisualTheme == .radialWheel {
                    SettingsLightDivider()

                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .frame(width: 14)

                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.activePillText)
                            .frame(width: 18)

                        Text(String(localized: "智能 / 更多（动态自适应扇区）"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)

                        Spacer()

                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(String(localized: "固定末尾 · 不可删除"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(LightThemeTokens.subtleSurface, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                        )
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(LightThemeTokens.activePillBackground.opacity(0.32))
                }
            }
            .lightCardSurface(cornerRadius: 8)

            Text(String(localized: "快捷技巧：按住 Option (⌥) 点击「复制」可自动净链或去换行复制；按住 ⌥ 点击「搜索」自动加双引号精确检索。"))
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggleBinding(for kind: CapsuleActionKind) -> Binding<Bool> {
        Binding(
            get: { capsuleConfig.isEnabled(kind, in: selectedMode, theme: triggerVisualTheme) },
            set: { newValue in
                var updated = capsuleConfig
                if updated.setEnabled(newValue, for: kind, in: selectedMode, theme: triggerVisualTheme) {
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

    // MARK: - Main Popup Top Bar (incl. OCR), Multi-Lens Explain & OCR Special Actions

    private var popupToolbarAndLensesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(localized: "主弹窗顶栏（含 OCR 页面）、解释视角与专项处理"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                Spacer()

                Button(String(localized: "恢复默认")) {
                    popupToolbarConfig = .default
                    customLensError = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 12) {
                // 1. Reorderable top-bar slots (minimum-1 guard)
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "顶栏槽位开关与排序（拖拽调整顺序，影响翻译 / 解释 / 询问 / OCR 弹窗）"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    List {
                        ForEach(popupToolbarConfig.slots) { item in
                            let isLastEnabled = item.isEnabled && !popupToolbarConfig.canDisableSlot(item.slot)
                            HStack(spacing: 10) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(LightThemeTokens.textTertiary)
                                    .frame(width: 14)

                                Image(systemName: item.slot.iconSystemName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(item.isEnabled ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                                    .frame(width: 18)

                                Text(item.slot.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(item.isEnabled ? LightThemeTokens.textPrimary : LightThemeTokens.textSecondary)

                                Spacer()

                                if isLastEnabled {
                                    Text(String(localized: "至少保留 1 项"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(LightThemeTokens.textTertiary)
                                }

                                Toggle("", isOn: Binding(
                                    get: { popupToolbarConfig.isSlotEnabled(item.slot) },
                                    set: { newValue in
                                        var updated = popupToolbarConfig
                                        if updated.setSlotEnabled(newValue, for: item.slot) {
                                            popupToolbarConfig = updated
                                        }
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                                .disabled(isLastEnabled)
                            }
                            .frame(height: 34)
                            .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                            .listRowBackground(LightThemeTokens.cardBackground)
                        }
                        .onMove { source, destination in
                            var updated = popupToolbarConfig
                            updated.moveSlots(fromOffsets: source, toOffset: destination)
                            popupToolbarConfig = updated
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .frame(height: CGFloat(popupToolbarConfig.slots.count) * 34 + 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                SettingsLightDivider()

                // 2. Top-bar dropdown & default lens switches
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "「解释」按钮启用分段下拉（支持多选组合 ≤3 种视角）"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text(String(localized: "点左侧直出默认解释，点右侧 ▾ 可单选秒切或勾选多项合并输出"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: $popupToolbarConfig.showExplainDropdown)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "默认解释视角"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text(String(localized: "直接点击「解释」主按钮时默认采用的思维视角"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { popupToolbarConfig.effectiveDefaultLensID },
                            set: { popupToolbarConfig.defaultExplainLensID = $0 }
                        )) {
                            ForEach(popupToolbarConfig.availableExplainLenses) { lens in
                                Text(lens.title).tag(lens.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 176)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "OCR 顶栏显示「处理 ▾」专项入口"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Text(String(localized: "截完图直接一键转 Markdown 表格、LaTeX 公式、代码修复或票据抽取"))
                                .font(.system(size: 11))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: $popupToolbarConfig.showOCRQuickToolsInToolbar)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                    }
                }

                SettingsLightDivider()

                // 3. Built-in 7 Explain lenses toggles
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "内置解释视角库（勾选后出现在「解释 ▾」下拉与卡片切换条）"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                        ForEach(BuiltInExplainLens.allCases) { lens in
                            HStack(spacing: 6) {
                                Image(systemName: lens.iconSystemName)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LightThemeTokens.activePillText)
                                    .frame(width: 15)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(lens.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(LightThemeTokens.textPrimary)
                                        .lineLimit(1)
                                    Text(lens.subtitle)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(LightThemeTokens.textTertiary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Toggle("", isOn: Binding(
                                    get: { popupToolbarConfig.isBuiltInLensEnabled(lens) },
                                    set: { newVal in
                                        var updated = popupToolbarConfig
                                        updated.setBuiltInLens(lens, enabled: newVal)
                                        popupToolbarConfig = updated
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                SettingsLightDivider()

                // 4. Custom user-defined Explain lenses (up to 6)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(localized: "自定义解释视角（最多 \(PopupToolbarConfig.maxCustomExplainLenses) 个，可参与多选组合）"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Text("\(popupToolbarConfig.customExplainLenses.count)/\(PopupToolbarConfig.maxCustomExplainLenses)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }

                    if !popupToolbarConfig.customExplainLenses.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(popupToolbarConfig.customExplainLenses) { lens in
                                HStack(spacing: 8) {
                                    Image(systemName: lens.iconSystemName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(LightThemeTokens.activePillText)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(lens.title)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(LightThemeTokens.textPrimary)
                                        Text(lens.instruction)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(LightThemeTokens.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    Spacer(minLength: 4)
                                    Toggle("", isOn: Binding(
                                        get: { lens.isEnabled },
                                        set: { newVal in
                                            var updated = popupToolbarConfig
                                            if let idx = updated.customExplainLenses.firstIndex(where: { $0.id == lens.id }) {
                                                updated.customExplainLenses[idx].isEnabled = newVal
                                                popupToolbarConfig = updated
                                            }
                                        }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()

                                    Button {
                                        var updated = popupToolbarConfig
                                        updated.customExplainLenses.removeAll { $0.id == lens.id }
                                        popupToolbarConfig = updated
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(LightThemeTokens.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(String(localized: "删除该自定义视角"))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }

                    if popupToolbarConfig.customExplainLenses.count < PopupToolbarConfig.maxCustomExplainLenses {
                        HStack(spacing: 6) {
                            TextField(String(localized: "视角名称（如：产品经理拆解）"), text: $newLensTitle)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)

                            TextField(String(localized: "输入该视角的解释指令（如：从用户价值、成本与风险三点分析）"), text: $newLensInstruction)
                                .textFieldStyle(.roundedBorder)

                            Button(String(localized: "添加")) {
                                addCustomExplainLens()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if let customLensError {
                        Text(customLensError)
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.errorText)
                    }
                }

                SettingsLightDivider()

                // 5. Screenshot / OCR Special Actions toggles
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "OCR 专项处理动作（在 OCR 顶栏「处理 ▾」中展示）"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                        ForEach(OCRSpecialAction.allCases) { action in
                            HStack(spacing: 6) {
                                Image(systemName: action.iconSystemName)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LightThemeTokens.activePillText)
                                    .frame(width: 15)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(action.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(LightThemeTokens.textPrimary)
                                        .lineLimit(1)
                                    Text(action.subtitle)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(LightThemeTokens.textTertiary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Toggle("", isOn: Binding(
                                    get: { popupToolbarConfig.isOCRActionEnabled(action) },
                                    set: { newVal in
                                        var updated = popupToolbarConfig
                                        updated.setOCRAction(action, enabled: newVal)
                                        popupToolbarConfig = updated
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }
            .padding(12)
            .lightCardSurface(cornerRadius: 8)
        }
    }

    private func addCustomExplainLens() {
        let title = newLensTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let inst = newLensInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            customLensError = String(localized: "请输入自定义视角名称。")
            return
        }
        guard !inst.isEmpty else {
            customLensError = String(localized: "请输入该视角的解释指令。")
            return
        }
        var updated = popupToolbarConfig
        updated.customExplainLenses.append(CustomExplainLens(title: title, instruction: inst))
        popupToolbarConfig = updated
        newLensTitle = ""
        newLensInstruction = ""
        customLensError = nil
    }
}
