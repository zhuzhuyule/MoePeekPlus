import Defaults
import SwiftUI

/// Settings tab for configuring optional 3-tier model routing (Fast / Advanced / Dedicated Translation).
struct ModelRoutingSettingsView: View {
    let registry: TranslationProviderRegistry

    @Default(.modelRouteFast) private var fastTarget
    @Default(.modelRouteAdvanced) private var advancedTarget
    @Default(.modelRouteTranslation) private var translationTarget

    private var llmProviders: [any TranslationProvider] {
        registry.providers.filter { $0.acceptsMarkdownInput && $0.isConfigured }
    }

    private var allConfiguredProviders: [any TranslationProvider] {
        registry.providers.filter { $0.isConfigured }
    }

    var body: some View {
        Form {
            Section("说明") {
                Text("三档模型路由均为可选项：留空「自动跟随默认」时，MoePeekPlus 会直接复用你在「Services / Order」中已启用的默认模型；若高级档未配置，点击「🧠 高级」将平滑回退并轻提示，不会报错中断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            tierSection(
                title: "⚡ 快速档（Fast）",
                subtitle: "用于日常「解释」与默认「询问」摘要，建议绑定延迟低、性价比高的模型（如 gpt-4o-mini / deepseek-chat / 本地 Ollama）。",
                providers: llmProviders,
                binding: $fastTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "🧠 高级档（Advanced）",
                subtitle: "用于复杂代码/报错深度解释或点击「🧠 高级」切档后的强推理问答（如 claude-sonnet / gpt-4o / deepseek-reasoner）。",
                providers: llmProviders,
                binding: $advancedTarget,
                allowModelOverride: true
            )

            tierSection(
                title: "🌐 专用翻译档（Translation）",
                subtitle: "可选指定「翻译」槽位的默认首选引擎（支持 DeepL / Apple / 翻译专用 LLM）；其余已配置引擎仍可在结果区一键「+ 对比翻译」。",
                providers: allConfiguredProviders,
                binding: $translationTarget,
                allowModelOverride: true
            )
        }
        .formStyle(.grouped)
        .padding()
        .preferredColorScheme(.light)
    }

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

        Section(title) {
            Picker("服务商：", selection: selectedProviderID) {
                Text("自动跟随默认").tag("")
                Divider()
                ForEach(providers, id: \.id) { provider in
                    Text(provider.displayName).tag(provider.id)
                }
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
                TextField("模型覆盖（留空使用该服务商默认模型）：", text: modelBinding)
                    .textFieldStyle(.roundedBorder)
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
