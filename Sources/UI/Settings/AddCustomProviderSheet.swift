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
            defaultModel: defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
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
