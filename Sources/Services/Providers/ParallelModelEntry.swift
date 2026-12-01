import Defaults
import Foundation

/// Protocol family for a parallel model entry that overrides the primary provider API.
enum ParallelModelProviderKind: String, Codable, CaseIterable, Equatable, Sendable, Defaults.Serializable {
    case openAICompatible = "openai"
    case anthropic = "anthropic"

    var displayName: String {
        switch self {
        case .openAICompatible:
            return String(localized: "OpenAI 兼容")
        case .anthropic:
            return "Anthropic"
        }
    }

    var defaultBaseURLPlaceholder: String {
        switch self {
        case .openAICompatible:
            return "https://api.openai.com/v1"
        case .anthropic:
            return "https://api.anthropic.com"
        }
    }

    var apiKeyPlaceholder: String {
        switch self {
        case .openAICompatible:
            return "sk-..."
        case .anthropic:
            return "sk-ant-..."
        }
    }
}

/// Structured parallel model configuration stored in `Defaults`.
/// SECURITY: Never stores API keys; override API keys live strictly in `KeychainSecretStore`.
struct ParallelModelEntry: Codable, Identifiable, Equatable, Sendable, Defaults.Serializable {
    var id: UUID
    var modelID: String
    var displayName: String?
    var inheritPrimaryAPI: Bool
    var providerKind: ParallelModelProviderKind
    var overrideBaseURL: String

    enum CodingKeys: String, CodingKey {
        case id
        case modelID
        case displayName
        case inheritPrimaryAPI
        case providerKind
        case overrideBaseURL
    }

    init(
        id: UUID = UUID(),
        modelID: String,
        displayName: String? = nil,
        inheritPrimaryAPI: Bool = true,
        providerKind: ParallelModelProviderKind = .openAICompatible,
        overrideBaseURL: String = ""
    ) {
        self.id = id
        self.modelID = modelID
        self.displayName = displayName
        self.inheritPrimaryAPI = inheritPrimaryAPI
        self.providerKind = providerKind
        self.overrideBaseURL = overrideBaseURL
    }

    var trimmedModelID: String {
        modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedDisplayName: String? {
        guard let raw = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// Deterministic Keychain account key for this entry's override API key.
    static func apiKeyAccount(providerID: String, entryID: UUID) -> String {
        "provider_\(providerID)_parallel_\(entryID.uuidString.lowercased())_apiKey"
    }

    func apiKeyAccount(for providerID: String) -> String {
        Self.apiKeyAccount(providerID: providerID, entryID: id)
    }

    func overrideAPIKey(providerID: String, store: KeychainSecretStore = .shared) -> String {
        store.secret(forKey: apiKeyAccount(for: providerID))
    }

    func setOverrideAPIKey(_ value: String, providerID: String, store: KeychainSecretStore = .shared) {
        store.setSecret(value, forKey: apiKeyAccount(for: providerID))
    }

    func deleteOverrideAPIKey(providerID: String, store: KeychainSecretStore = .shared) {
        store.deleteSecret(forKey: apiKeyAccount(for: providerID))
    }

    func effectiveBaseURL(primaryBaseURL: String) -> String {
        inheritPrimaryAPI ? primaryBaseURL : overrideBaseURL
    }
}

/// Runtime endpoint override attached to `ModelSlotProvider` when a parallel model
/// opts out of inheriting the primary provider's API configuration.
struct ParallelEndpointOverride: Equatable, Sendable {
    let entryID: UUID
    let baseURL: String
    let apiKeyAccount: String
    let providerKind: ParallelModelProviderKind
    let displayName: String?

    init(
        entryID: UUID,
        baseURL: String,
        apiKeyAccount: String,
        providerKind: ParallelModelProviderKind,
        displayName: String? = nil
    ) {
        self.entryID = entryID
        self.baseURL = baseURL
        self.apiKeyAccount = apiKeyAccount
        self.providerKind = providerKind
        self.displayName = displayName
    }
}
