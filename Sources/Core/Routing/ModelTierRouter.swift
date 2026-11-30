import Defaults
import Foundation

/// Three-tier model routing roles for MoePeekPlus (all optional; unconfigured tiers gracefully fall back).
enum ModelTier: String, CaseIterable, Codable, Sendable, Identifiable {
    case fast
    case advanced
    case translation

    var id: String { rawValue }

    var title: String {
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

/// Optional target pointing a tier at a configured provider (with an optional model override).
struct ModelRouteTarget: Codable, Equatable, Sendable, Defaults.Serializable {
    var providerID: String
    var modelOverride: String?

    var trimmedModelOverride: String? {
        guard let raw = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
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

    init(
        fast: ModelRouteTarget? = nil,
        advanced: ModelRouteTarget? = nil,
        translation: ModelRouteTarget? = nil
    ) {
        self.fast = fast
        self.advanced = advanced
        self.translation = translation
    }

    static func fromDefaults() -> ModelTierConfig {
        ModelTierConfig(
            fast: Defaults[.modelRouteFast],
            advanced: Defaults[.modelRouteAdvanced],
            translation: Defaults[.modelRouteTranslation]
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

/// Pure, deterministic 3-tier model router with graceful fallback when a tier is unconfigured
/// or points to a removed/unconfigured provider.
enum ModelTierRouter {
    @MainActor
    static func resolve(
        tier: ModelTier,
        config: ModelTierConfig,
        in registry: TranslationProviderRegistry,
        requireLLM: Bool = true
    ) -> ModelTierResolution {
        switch tier {
        case .fast:
            if let target = config.fast {
                if let resolved = resolveTarget(target, in: registry, requireLLM: requireLLM) {
                    return ModelTierResolution(provider: resolved, resolvedTier: .fast, didFallback: false, fallbackNotice: nil)
                }
                let fallback = defaultFallbackProvider(in: registry, requireLLM: requireLLM)
                    ?? config.advanced.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM) }
                return ModelTierResolution(
                    provider: fallback,
                    resolvedTier: .fast,
                    didFallback: true,
                    fallbackNotice: fallback != nil ? String(localized: "快速档模型不可用，已自动回退至默认模型") : nil
                )
            }
            let defaultProvider = defaultFallbackProvider(in: registry, requireLLM: requireLLM)
                ?? config.advanced.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM) }
            return ModelTierResolution(provider: defaultProvider, resolvedTier: .fast, didFallback: false, fallbackNotice: nil)

        case .advanced:
            if let target = config.advanced,
               let resolved = resolveTarget(target, in: registry, requireLLM: requireLLM)
            {
                return ModelTierResolution(provider: resolved, resolvedTier: .advanced, didFallback: false, fallbackNotice: nil)
            }
            let fallback = config.fast.flatMap { resolveTarget($0, in: registry, requireLLM: requireLLM) }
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
            guard let target = config.translation else {
                return ModelTierResolution(provider: nil, resolvedTier: .translation, didFallback: false, fallbackNotice: nil)
            }
            if let resolved = resolveTarget(target, in: registry, requireLLM: false) {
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
        requireLLM: Bool
    ) -> (any TranslationProvider)? {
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
