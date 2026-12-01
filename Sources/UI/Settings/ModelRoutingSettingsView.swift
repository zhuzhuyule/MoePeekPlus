import Defaults
import SwiftUI

/// Settings tab「模型路由」for 3-tier model routing (Fast / Advanced / Translation)
/// and editable built-in action system prompts with single & batch reset to default.
struct ModelRoutingSettingsView: View {
    let registry: TranslationProviderRegistry

    @Default(.modelRouteFast) private var fastTarget
    @Default(.modelRouteAdvanced) private var advancedTarget
    @Default(.modelRouteTranslation) private var translationTarget
    @Default(.customActionSystemPrompts) private var customActionPrompts

    @State private var expandedPromptKind: BuiltInActionPromptKind? = .explain

    private var llmProviders: [any TranslationProvider] {
        registry.providers.filter { $0.acceptsMarkdownInput && $0.isConfigured }
    }

    private var allConfiguredProviders: [any TranslationProvider] {
        registry.providers.filter { $0.isConfigured }
    }

    private var hasAnyCustomPrompt: Bool {
        BuiltInActionPromptKind.allCases.contains { isPromptCustomized($0) }
    }

    var body: some View {
        SettingsLightCanvas {
            SettingsLightSection("三档模型路由说明") {
                Text("三档模型路由均为可选项：留空「自动跟随默认」时，MoePeekPlus 会直接复用你在「Services / Order」中已启用的默认模型；若高级档未配置，点击「高级」将平滑回退并轻提示，不会报错中断。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            tierSection(
                title: "快速档（Fast）",
                subtitle: "用于日常「解释」与默认「询问」摘要，建议绑定延迟低、性价比高的模型（如 gpt-4o-mini / deepseek-chat / 本地 Ollama）。",
                providers: llmProviders,
                binding: $fastTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "高级档（Advanced）",
                subtitle: "用于复杂代码/报错深度解释或点击「高级」切档后的强推理问答（如 claude-sonnet / gpt-4o / deepseek-reasoner）。",
                providers: llmProviders,
                binding: $advancedTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "专用翻译档（Translation）",
                subtitle: "可选指定「翻译」槽位的默认首选引擎（支持 DeepL / Apple / 翻译专用 LLM）；其余已配置引擎仍可在结果区一键「+ 对比翻译」。",
                providers: allConfiguredProviders,
                binding: $translationTarget,
                allowModelOverride: true
            )

            builtInActionPromptsSection
        }
    }

    // MARK: - Tier Section

    @ViewBuilder
    private func tierSection(
        title: String,
        subtitle: String,
        providers: [any TranslationProvider],
        binding: Binding<ModelRouteTarget?>,
        allowModelOverride: Bool
    ) -> some View {
        let selectedProviderID = Binding<String>(
            get: { binding.wrappedValue?.providerID ?? "" },
            set: { newID in
                if newID.isEmpty {
                    binding.wrappedValue = nil
                } else {
                    let existingOverride = binding.wrappedValue?.providerID == newID ? binding.wrappedValue?.modelOverride : nil
                    binding.wrappedValue = ModelRouteTarget(providerID: newID, modelOverride: existingOverride)
                }
            }
        )

        let selectedProvider = providers.first(where: { $0.id == binding.wrappedValue?.providerID })

        SettingsLightSection(title, subtitle: subtitle) {
            HStack(spacing: 12) {
                Text("服务商")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .frame(width: 72, alignment: .leading)

                Picker("服务商", selection: selectedProviderID) {
                    Text("自动跟随默认").tag("")
                    Divider()
                    ForEach(providers, id: \.id) { provider in
                        Text(provider.displayName).tag(provider.id)
                    }
                }
                .labelsHidden()
            }

            if allowModelOverride, let selectedProvider, selectedProvider.acceptsMarkdownInput {
                let modelBinding = Binding<String>(
                    get: { binding.wrappedValue?.modelOverride ?? "" },
                    set: { newModel in
                        guard var current = binding.wrappedValue else { return }
                        let trimmed = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
                        current.modelOverride = trimmed.isEmpty ? nil : trimmed
                        binding.wrappedValue = current
                    }
                )
                HStack(spacing: 12) {
                    Text("模型覆盖")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(width: 72, alignment: .leading)

                    TextField("留空使用该服务商默认模型", text: modelBinding)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    // MARK: - Built-in Action System Prompts

    private var builtInActionPromptsSection: some View {
        SettingsLightSection(
            "内置动作系统提示词",
            subtitle: "可按需自定义解释、排障、询问、VLM 识图、查词与要点提炼的系统提示词；清空或点击「恢复默认」即自动回退内置默认模板。"
        ) {
            Button("全部恢复默认") {
                ActionPromptTemplates.resetAllCustomPrompts()
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.borderless)
            .foregroundStyle(hasAnyCustomPrompt ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
            .disabled(!hasAnyCustomPrompt)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(BuiltInActionPromptKind.allCases) { kind in
                    promptEditorItem(for: kind)
                }
            }
        }
    }

    @ViewBuilder
    private func promptEditorItem(for kind: BuiltInActionPromptKind) -> some View {
        let isExpanded = expandedPromptKind == kind
        let customized = isPromptCustomized(kind)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expandedPromptKind = isExpanded ? nil : kind
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .frame(width: 12)

                        Text(kind.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)

                        if customized {
                            Text("已自定义")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.activePillText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(LightThemeTokens.activePillBackground, in: Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button("恢复默认") {
                    ActionPromptTemplates.resetCustomPrompt(for: kind)
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .foregroundStyle(customized ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                .disabled(!customized)
            }

            if isExpanded {
                Text(kind.hint)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                TextEditor(text: promptBinding(for: kind))
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(minHeight: 84, maxHeight: 132)
                    .padding(6)
                    .background(LightThemeTokens.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
            }
        }
        .padding(10)
        .background(LightThemeTokens.subtleSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }

    private func isPromptCustomized(_ kind: BuiltInActionPromptKind) -> Bool {
        guard let custom = customActionPrompts[kind.rawValue] else { return false }
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && custom != kind.defaultPrompt
    }

    private func promptBinding(for kind: BuiltInActionPromptKind) -> Binding<String> {
        Binding(
            get: {
                if let custom = customActionPrompts[kind.rawValue],
                   !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return custom
                }
                return kind.defaultPrompt
            },
            set: { newValue in
                ActionPromptTemplates.setCustomPrompt(newValue, for: kind)
            }
        )
    }
}
