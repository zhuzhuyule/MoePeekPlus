import Defaults
import SwiftUI

struct AddCustomProviderSheet: View {
    let registry: TranslationProviderRegistry
    @Binding var selectedProviderID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var defaultModel = ""
    @State private var apiKey = ""
    @State private var supportsVision = false

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ProviderEndpointURL.normalizeBaseURL(baseURL) != nil
            && !defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Custom Provider")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            SettingsLightCard(spacing: 10, padding: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("My API", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Base URL")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("https://api.example.com/v1", text: $baseURL)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Default Model")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("gpt-4o-mini", text: $defaultModel)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API Key")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    SecureField("sk-... (Optional)", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("支持视觉识图（VLM）", isOn: $supportsVision)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Text("开启后可直接用于截图识图与 VLM OCR，不受自定义模型别名限制。")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { addProvider() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
    }

    private func addProvider() {
        let normalizedURL = ProviderEndpointURL.normalizeBaseURL(baseURL)
            ?? baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let def = CustomProviderDefinition(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultBaseURL: normalizedURL,
            defaultModel: defaultModel.trimmingCharacters(in: .whitespacesAndNewlines),
            supportsVision: supportsVision
        )
        registry.addCustomProvider(def)
        if let trimmedKey = ProviderEndpointURL.normalizedAPIKey(apiKey),
           let oai = registry.provider(withID: def.id) as? OpenAICompatibleProvider
        {
            oai.setAPIKey(trimmedKey)
        }
        selectedProviderID = def.id
        dismiss()
    }
}
