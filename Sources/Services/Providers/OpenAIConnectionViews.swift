import SwiftUI

/// Trailing accessory for a model text field: fetch progress, model dropdown, or refresh button.
struct ModelFetchAccessory: View {
    let connectionManager: OpenAIConnectionManager
    @Binding var model: String
    let baseURL: String
    let apiKey: String
    var extraHeaders: [String: String]? = nil

    var body: some View {
        if connectionManager.isFetchingModels {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.small)
                Button {
                    connectionManager.cancelInFlight()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "取消拉取"))
            }
        } else if !connectionManager.fetchedModels.isEmpty {
            HStack(spacing: 2) {
                Menu {
                    ForEach(connectionManager.fetchedModels, id: \.self) { id in
                        Button(id) { model = id }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    Task { await connectionManager.fetchModels(baseURL: baseURL, apiKey: apiKey, extraHeaders: extraHeaders) }
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                }
                .buttonStyle(.borderless)
                .help("Refresh model list")
            }
        } else {
            Button {
                Task { await connectionManager.fetchModels(baseURL: baseURL, apiKey: apiKey, extraHeaders: extraHeaders) }
            } label: {
                Image(systemName: "arrow.clockwise.circle")
            }
            .buttonStyle(.borderless)
            .disabled(ProviderEndpointURL.normalizeBaseURL(baseURL) == nil)
            .help("Fetch available models")
        }
    }
}

/// Connection test button with progress indicator and result display.
struct ConnectionTestView: View {
    let connectionManager: OpenAIConnectionManager
    let baseURL: String
    let apiKey: String
    let model: String
    var extraHeaders: [String: String]? = nil

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await connectionManager.testConnection(baseURL: baseURL, apiKey: apiKey, model: model, extraHeaders: extraHeaders) }
            } label: {
                Label("Test Connection", systemImage: "bolt.horizontal")
            }
            .disabled(ProviderEndpointURL.normalizeBaseURL(baseURL) == nil || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connectionManager.isTestingConnection)

            if connectionManager.isTestingConnection {
                ProgressView()
                    .controlSize(.small)
                Button {
                    connectionManager.cancelInFlight()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "取消测试"))
            }

            if let result = connectionManager.testResult {
                switch result {
                case let .success(latencyMs):
                    Label("Connection successful (\(latencyMs)ms)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(LightThemeTokens.toastCheckmark)
                        .font(.caption)
                case let .failure(message):
                    Label(message, systemImage: "xmark.circle.fill")
                        .foregroundStyle(LightThemeTokens.errorText)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
