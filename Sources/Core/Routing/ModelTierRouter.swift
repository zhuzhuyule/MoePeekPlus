import Defaults
import Foundation
import SwiftUI

/// Three-tier model routing (Phase 1.5 Module D):
/// - `fast`: low-latency default for Explain & Ask summaries.
/// - `advanced`: stronger reasoning model for deep Explain / complex Ask.
/// - `translation`: optional dedicated engine for Translate (defaults to inheriting primary models).
enum ModelTier: String, CaseIterable, Codable, Identifiable, Sendable, Defaults.Serializable {
    case fast
    case advanced
    case translation

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fast: String(localized: "快速")
        case .advanced: String(localized: "高级")
        case .translation: String(localized: "专用翻译")
        }
    }

    var shortLabel: String {
        switch self {
        case .fast: String(localized: "⚡ 快速")
        case .advanced: String(localized: "🧠 高级")
        case .translation: String(localized: "🌐 专用翻译")
        }
    }

    var iconSystemName: String {
        switch self {
        case .fast: "bolt.fill"
        case .advanced: "brain.head.profile"
        case .translation: "globe"
        }
    }
}

/// Optional target pointing a tier at a configured provider (with an optional model override)
/// or an independent custom HTTP/HTTPS endpoint whose API Key lives exclusively in `KeychainSecretStore`.
struct ModelRouteTarget: Codable, Equatable, Sendable, Defaults.Serializable {
    static let customEndpointProviderID = "__custom_translation_endpoint__"
    static let customEndpointEntryUUID = UUID(uuidString: "A5E1D902-7D2F-4E91-9A34-1C94827F0001")!

    var providerID: String
    var modelOverride: String?
    /// Independent endpoint Base URL when `providerID == customEndpointProviderID`.
    /// API Key is NEVER stored here — it lives exclusively in Keychain under `KeychainSecretStore.translationRouteAPIKeyAccount`.
    var customBaseURL: String?
    var customProviderKind: ParallelModelProviderKind?
    var customDisplayName: String?

    init(
        providerID: String,
        modelOverride: String? = nil,
        customBaseURL: String? = nil,
        customProviderKind: ParallelModelProviderKind? = nil,
        customDisplayName: String? = nil
    ) {
        self.providerID = providerID
        self.modelOverride = modelOverride
        self.customBaseURL = customBaseURL
        self.customProviderKind = customProviderKind
        self.customDisplayName = customDisplayName
    }

    var isCustomEndpoint: Bool {
        providerID == Self.customEndpointProviderID
    }

    var trimmedModelOverride: String? {
        guard let raw = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var trimmedCustomBaseURL: String? {
        guard let raw = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }
}

/// Snapshot of the user's 3-tier routing settings.
struct ModelTierConfig: Equatable, Sendable {
    var fast: ModelRouteTarget?
    var advanced: ModelRouteTarget?
    var translation: ModelRouteTarget?
    /// When `true` (default), dedicated translation routing inherits the primary enabled models
    /// without overriding them.
    var translationInheritsPrimary: Bool

    init(
        fast: ModelRouteTarget? = nil,
        advanced: ModelRouteTarget? = nil,
        translation: ModelRouteTarget? = nil,
        translationInheritsPrimary: Bool? = nil
    ) {
        self.fast = fast
        self.advanced = advanced
        self.translation = translation
        self.translationInheritsPrimary = translationInheritsPrimary ?? (translation == nil)
    }

    /// Single source of truth for legacy upgrade migration of `modelRouteTranslationInheritPrimary`.
    /// - Returns stored preference when explicitly set.
    /// - When absent on upgrade and a legacy `modelRouteTranslation` target exists, persists `false`
    ///   so both runtime (`fromDefaults()`) and Settings UI (`ModelRoutingSettingsView`) stay aligned.
    /// - On fresh installs (`modelRouteTranslation == nil`), returns `true`.
    @discardableResult
    static func resolveAndSyncTranslationInheritPrimary(
        defaults: UserDefaults = .standard,
        domainName: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let keyName = Defaults.Keys.modelRouteTranslationInheritPrimary.name
        // Inspect persistent storage rather than `defaults.object(forKey:)`, because `Defaults.Key`
        // registers `default: true` in the registration domain and would mask legacy upgrades.
        let persistedValue: Any?
        if let domainName, let domain = defaults.persistentDomain(forName: domainName) {
            persistedValue = domain[keyName]
        } else if defaults !== UserDefaults.standard {
            persistedValue = defaults.object(forKey: keyName)
        } else {
            persistedValue = nil
        }

        if let explicitBool = persistedValue as? Bool {
            return explicitBool
        }
        if let explicitNumber = persistedValue as? NSNumber {
            return explicitNumber.boolValue
        }

        let hasLegacyTranslationTarget: Bool
        if defaults === UserDefaults.standard {
            hasLegacyTranslationTarget = Defaults[.modelRouteTranslation] != nil
        } else {
            hasLegacyTranslationTarget = defaults.object(forKey: Defaults.Keys.modelRouteTranslation.name) != nil
        }
        if hasLegacyTranslationTarget {
            if defaults === UserDefaults.standard {
                Defaults[.modelRouteTranslationInheritPrimary] = false
            } else {
                defaults.set(false, forKey: keyName)
            }
            return false
        }
        return true
    }

    static func fromDefaults() -> ModelTierConfig {
        let translationTarget = Defaults[.modelRouteTranslation]
        let inheritsPrimary = resolveAndSyncTranslationInheritPrimary()
        return ModelTierConfig(
            fast: Defaults[.modelRouteFast],
            advanced: Defaults[.modelRouteAdvanced],
            translation: translationTarget,
            translationInheritsPrimary: inheritsPrimary
        )
    }
}

/// Resolution output from `ModelTierRouter.resolve(...)`.
struct ModelTierResolution: Sendable {
    let provider: (any TranslationProvider)?
    let resolvedTier: ModelTier
    let didFallback: Bool
    let fallbackNotice: String?
}

/// Lightweight anchor provider wrapped by `ModelSlotProvider` when a dedicated translation route
/// uses an independent Base URL / API Key / Model ID instead of a registered provider.
private struct DedicatedTranslationAnchorProvider: TranslationProvider {
    let id = "dedicated_translation"
    let displayName = String(localized: "专用翻译")
    let iconSystemName = "globe"
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true
    @MainActor var isConfigured: Bool { true }

    func translateStream(
        _: String,
        from _: String?,
        to _: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: TranslationError.invalidURL)
        }
    }

    @MainActor func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
}

/// Pure, deterministic 3-tier model router with graceful fallback when a tier is unconfigured
/// or points to a removed/unconfigured provider.
enum ModelTierRouter {
    @MainActor
    static func resolve(
        tier: ModelTier,
        config: ModelTierConfig,
        in registry: TranslationProviderRegistry,
        requireLLM: Bool = true,
        secretStore: KeychainSecretStore = .shared,
        session: URLSession = translationURLSession
    ) -> ModelTierResolution {
        switch tier {
        case .fast:
            if let target = config.fast {
                if let resolved = resolveTarget(target, in: registry, requireLLM: requireLLM, secretStore: secretStore, session: session) {
                    return ModelTierResolution(provider: resolved, resolvedTier: .fast, didFallback: false, fallbackNotice: nil)
                }
                let fallback = defaultFallbackProvider(in: registry, requireLLM: requireLLM)
                    ?? config.advanced.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM, secretStore: secretStore, session: session) }
                return ModelTierResolution(
                    provider: fallback,
                    resolvedTier: .fast,
                    didFallback: true,
                    fallbackNotice: fallback != nil ? String(localized: "快速档模型不可用，已自动回退至默认模型") : nil
                )
            }
            let defaultProvider = defaultFallbackProvider(in: registry, requireLLM: requireLLM)
                ?? config.advanced.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM, secretStore: secretStore, session: session) }
            return ModelTierResolution(provider: defaultProvider, resolvedTier: .fast, didFallback: false, fallbackNotice: nil)

        case .advanced:
            if let target = config.advanced,
               let resolved = resolveTarget(target, in: registry, requireLLM: requireLLM, secretStore: secretStore, session: session)
            {
                return ModelTierResolution(provider: resolved, resolvedTier: .advanced, didFallback: false, fallbackNotice: nil)
            }
            let fallback = config.fast.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM, secretStore: secretStore, session: session) }
                ?? defaultFallbackProvider(in: registry, requireLLM: requireLLM)
            let notice: String? = fallback != nil
                ? (config.advanced == nil
                    ? String(localized: "未配置高级模型，已回退至当前默认模型（可在「模型路由」设置）")
                    : String(localized: "高级档模型不可用，已自动回退至默认模型"))
                : nil
            return ModelTierResolution(
                provider: fallback,
                resolvedTier: .fast,
                didFallback: true,
                fallbackNotice: notice
            )

        case .translation:
            if config.translationInheritsPrimary {
                return ModelTierResolution(provider: nil, resolvedTier: .translation, didFallback: false, fallbackNotice: nil)
            }
            guard let target = config.translation else {
                return ModelTierResolution(provider: nil, resolvedTier: .translation, didFallback: false, fallbackNotice: nil)
            }
            if let resolved = resolveTarget(target, in: registry, requireLLM: false, secretStore: secretStore, session: session) {
                return ModelTierResolution(provider: resolved, resolvedTier: .translation, didFallback: false, fallbackNotice: nil)
            }
            let fallback = registry.enabledSlots.first(where: { $0.isConfigured })
                ?? registry.providers.first(where: { $0.isConfigured })
            return ModelTierResolution(
                provider: fallback,
                resolvedTier: .translation,
                didFallback: true,
                fallbackNotice: fallback != nil ? String(localized: "专用翻译模型不可用，已回退至默认翻译引擎") : nil
            )
        }
    }

    @MainActor
    static func resolveTarget(
        _ target: ModelRouteTarget,
        in registry: TranslationProviderRegistry,
        requireLLM: Bool,
        secretStore: KeychainSecretStore = .shared,
        session: URLSession = translationURLSession
    ) -> (any TranslationProvider)? {
        if target.isCustomEndpoint {
            guard let rawURL = target.trimmedCustomBaseURL,
                  let normalizedURL = ProviderEndpointURL.normalizeBaseURL(rawURL),
                  let modelID = target.trimmedModelOverride
            else {
                return nil
            }
            let override = ParallelEndpointOverride(
                entryID: ModelRouteTarget.customEndpointEntryUUID,
                baseURL: normalizedURL,
                apiKeyAccount: KeychainSecretStore.translationRouteAPIKeyAccount,
                providerKind: target.customProviderKind ?? .openAICompatible,
                displayName: target.customDisplayName
            )
            return ModelSlotProvider(
                inner: DedicatedTranslationAnchorProvider(),
                modelOverride: modelID,
                endpointOverride: override,
                overrideSession: session,
                overrideSecretStore: secretStore
            )
        }

        guard let base = registry.providers.first(where: { $0.id == target.providerID && $0.isConfigured }) else {
            return nil
        }
        if requireLLM, !base.acceptsMarkdownInput {
            return nil
        }
        if let override = target.trimmedModelOverride, base.acceptsMarkdownInput {
            return ModelSlotProvider(inner: base, modelOverride: override)
        }
        return base
    }

    @MainActor
    private static func defaultFallbackProvider(
        in registry: TranslationProviderRegistry,
        requireLLM: Bool
    ) -> (any TranslationProvider)? {
        if let enabled = registry.enabledSlots.first(where: { (!requireLLM || $0.acceptsMarkdownInput) && $0.isConfigured }) {
            return enabled
        }
        return registry.providers.first(where: { (!requireLLM || $0.acceptsMarkdownInput) && $0.isConfigured })
    }

    /// Configured providers suitable for concurrent one-click「+ 对比翻译」chips.
    @MainActor
    static func comparisonCandidates(
        in registry: TranslationProviderRegistry,
        primarySlotIDs: Set<String>,
        limit: Int = 5
    ) -> [any TranslationProvider] {
        var result: [any TranslationProvider] = []
        var seenIDs = primarySlotIDs
        for provider in registry.providers where provider.isConfigured {
            guard !seenIDs.contains(provider.id) else { continue }
            seenIDs.insert(provider.id)
            result.append(provider)
            if result.count >= limit { break }
        }
        return result
    }
}
