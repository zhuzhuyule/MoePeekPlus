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

/// Settings tab「快捷交互」:
/// - Top 116pt live preview canvas (`#F8FAFC` + micro-dot grid) embedding real `TriggerCapsuleView(isPreview: true)`
/// - Drag-reorderable 38pt action list with minimum-1 guard & reset button
/// - Search engine selector (`%s` / `{query}` validation without overwriting last valid config)
/// - Menu bar right-click action & clipboard monitor opt-in switch
struct CapsuleCustomizationView: View {
    @Default(.capsuleActionConfig) private var capsuleConfig
    @Default(.searchEngineConfig) private var persistedSearchConfig
    @Default(.menuBarRightClickAction) private var menuBarRightClickAction
    @Default(.clipboardMonitorEnabled) private var clipboardMonitorEnabled

    @State private var selectedMode: CapsuleActionMode = .selection
    @State private var searchState: SearchEngineSettingsState = SearchEngineSettingsState(
        persistedConfig: Defaults[.searchEngineConfig]
    )

    private var currentItems: [CapsuleActionItem] {
        capsuleConfig.actions(for: selectedMode)
    }

    private var enabledCount: Int {
        capsuleConfig.enabledActions(for: selectedMode).count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewSection
                actionListSection
                searchEngineSection
                menuBarAndClipboardSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
        .onAppear {
            searchState = SearchEngineSettingsState(persistedConfig: persistedSearchConfig)
        }
    }

    // MARK: - Top Live Preview Canvas (116pt)

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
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

            ZStack {
                microDotGridCanvas
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                GeometryReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            Spacer(minLength: 0)
                            TriggerCapsuleView(
                                isPreview: true,
                                mode: selectedMode,
                                config: capsuleConfig
                            )
                            Spacer(minLength: 0)
                        }
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                    }
                }
            }
            .frame(height: 116)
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
                    Text(String(localized: "当前已启用 \(enabledCount) 项，建议保持 5 项以内以获得更紧凑的悬浮胶囊体验。"))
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
                Text(String(localized: "快捷动作排序与开关（拖拽调整顺序）"))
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
