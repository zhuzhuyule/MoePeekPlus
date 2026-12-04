import Defaults
import SwiftUI

/// Editable row model for custom HTTP headers in `AddCustomProviderSheet` and `OpenAIConfigFields`.
struct CustomHeaderDraftRow: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var value: String

    init(id: UUID = UUID(), name: String = "", value: String = "") {
        self.id = id
        self.name = name
        self.value = value
    }
}

/// Pure, unit-testable validator for the Custom LLM creation/editing form.
enum CustomProviderFormValidator: Sendable {
    struct ValidationResult: Equatable, Sendable {
        let normalizedBaseURL: String?
        let sanitizedHeaders: [String: String]
        let errorMessage: String?

        var isValid: Bool {
            errorMessage == nil && normalizedBaseURL != nil
        }
    }

    static func validate(
        name: String,
        baseURL: String,
        defaultModel: String,
        headers: [CustomHeaderDraftRow]
    ) -> ValidationResult {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            return ValidationResult(
                normalizedBaseURL: nil,
                sanitizedHeaders: [:],
                errorMessage: String(localized: "请填写服务名称")
            )
        }
        guard let normalizedURL = ProviderEndpointURL.normalizeBaseURL(baseURL) else {
            return ValidationResult(
                normalizedBaseURL: nil,
                sanitizedHeaders: [:],
                errorMessage: String(localized: "请填写合法的 Base URL（支持 http:// 或 https://）")
            )
        }
        let trimmedModel = defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedModel.isEmpty {
            return ValidationResult(
                normalizedBaseURL: normalizedURL,
                sanitizedHeaders: [:],
                errorMessage: String(localized: "请填写默认模型 ID")
            )
        }

        let headerValidation = validateHeaders(headers)
        if let headerError = headerValidation.errorMessage {
            return ValidationResult(
                normalizedBaseURL: normalizedURL,
                sanitizedHeaders: [:],
                errorMessage: headerError
            )
        }

        return ValidationResult(
            normalizedBaseURL: normalizedURL,
            sanitizedHeaders: headerValidation.sanitized,
            errorMessage: nil
        )
    }

    static func validateHeaders(_ rows: [CustomHeaderDraftRow]) -> (sanitized: [String: String], errorMessage: String?) {
        var result: [String: String] = [:]
        var seenLowercased = Set<String>()
        for row in rows {
            let isCompletelyEmpty = row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && row.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isCompletelyEmpty {
                continue
            }
            if let error = HTTPHeaderSanitizer.validationError(name: row.name, value: row.value) {
                return ([:], error)
            }
            let cleanName = row.name.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let cleanValue = row.value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let lower = cleanName.lowercased()
            if !seenLowercased.insert(lower).inserted {
                return ([:], String(localized: "存在重复的自定义请求头「\(cleanName)」"))
            }
            result[cleanName] = cleanValue
        }
        return (result, nil)
    }
}

struct AddCustomProviderSheet: View {
    let registry: TranslationProviderRegistry
    @Binding var selectedProviderID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var defaultModel = ""
    @State private var apiKey = ""
    @State private var supportsVision = false
    @State private var protocolKind: CustomLLMProtocol = .openAIChatCompletions
    @State private var customHeaderRows: [CustomHeaderDraftRow] = []
    @State private var showAdvancedOptions = false
    @State private var inlineError: String?

    private var formValidation: CustomProviderFormValidator.ValidationResult {
        CustomProviderFormValidator.validate(
            name: name,
            baseURL: baseURL,
            defaultModel: defaultModel,
            headers: customHeaderRows
        )
    }

    private var isValid: Bool {
        formValidation.isValid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("添加自定义 LLM")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                Spacer()

                Text(protocolKind.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                    )
            }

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

                SettingsLightDivider()

                DisclosureGroup("高级选项（可选：兼容模式 / 自定义请求头）", isExpanded: $showAdvancedOptions) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("兼容模式")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                            Spacer()
                            Text(protocolKind.displayName)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("自定义请求头 (HTTP Headers)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(LightThemeTokens.textSecondary)
                                Spacer()
                                Button {
                                    customHeaderRows.append(CustomHeaderDraftRow())
                                } label: {
                                    Label("添加请求头", systemImage: "plus")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(LightThemeTokens.activePillText)
                            }

                            ForEach($customHeaderRows) { $row in
                                HStack(spacing: 6) {
                                    TextField("Header-Name", text: $row.name)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 130)
                                    TextField("Value", text: $row.value)
                                        .textFieldStyle(.roundedBorder)
                                    Button {
                                        customHeaderRows.removeAll { $0.id == row.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(LightThemeTokens.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(String(localized: "移除此请求头"))
                                }
                            }

                            Text("自动拦截换行控制字符及 Host / Content-Type / Content-Length 等保留请求头。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LightThemeTokens.textPrimary)
            }

            if let errorMessage = inlineError ?? activeHeaderError {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .fixedSize(horizontal: false, vertical: true)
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
        .frame(width: 420)
        .background(LightThemeTokens.subtleSurface)
        .onChange(of: name) { _, _ in inlineError = nil }
        .onChange(of: baseURL) { _, _ in inlineError = nil }
        .onChange(of: defaultModel) { _, _ in inlineError = nil }
        .onChange(of: customHeaderRows) { _, _ in inlineError = nil }
    }

    private var activeHeaderError: String? {
        CustomProviderFormValidator.validateHeaders(customHeaderRows).errorMessage
    }

    private func addProvider() {
        let validation = formValidation
        guard validation.isValid, let normalizedURL = validation.normalizedBaseURL else {
            inlineError = validation.errorMessage
            return
        }
        let def = CustomProviderDefinition(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultBaseURL: normalizedURL,
            defaultModel: defaultModel.trimmingCharacters(in: .whitespacesAndNewlines),
            supportsVision: supportsVision,
            protocolKind: protocolKind,
            customHeaders: validation.sanitizedHeaders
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
