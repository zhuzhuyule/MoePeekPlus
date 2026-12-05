import Defaults
import Foundation

/// Pre-flight vision capability checker for VLM direct screenshot analysis.
/// Guarantees zero network calls when the selected model cannot accept image inputs.
enum VisionCapabilityChecker {
    struct VisionProviderCandidate: Identifiable, Equatable, Sendable {
        let id: String
        let providerID: String
        let displayName: String
        let modelID: String
    }

    /// Resolves the effective model ID for any LLM provider or `ModelSlotProvider`.
    @MainActor
    static func modelID(for provider: any TranslationProvider) -> String {
        if let slot = provider as? ModelSlotProvider {
            return slot.modelOverride
        }
        if let parallel = provider as? any ParallelModelProvider {
            return Defaults[parallel.modelKey]
        }
        return provider.id
    }

    /// Unified Defaults key for a provider's explicit VLM (vision) capability override.
    static func supportsVisionKey(for providerID: String) -> Defaults.Key<Bool> {
        Defaults.Key<Bool>(
            "provider_\(providerID)_supportsVision",
            default: providerID == TranslationProviderRegistry.bilibiliIndexTranslateID
        )
    }

    /// Returns whether `provider` has an explicit user-confirmed vision/VLM override enabled.
    /// Hard-blocks `.localCLI` (ACP) providers regardless of any flag or wrapper.
    @MainActor
    static func isExplicitVisionEnabled(for provider: any TranslationProvider) -> Bool {
        guard provider.category != .localCLI, provider.supportsVisionImageInput else { return false }
        if let slot = provider as? ModelSlotProvider {
            guard slot.inner.category != .localCLI else { return false }
            if slot.explicitVisionEnabled {
                return true
            }
            return isExplicitVisionEnabled(for: slot.inner)
        }
        if let openAI = provider as? OpenAICompatibleProvider {
            return Defaults[openAI.supportsVisionKey]
        }
        if let parallel = provider as? any ParallelModelProvider {
            return Defaults[parallel.supportsVisionKey]
        }
        return Defaults[supportsVisionKey(for: provider.configurationID)]
    }

    /// Provider-aware pre-flight vision check:
    /// 1. Hard-rejects `.localCLI` (ACP) and non-image providers (unbypassable).
    /// 2. Immediately allows providers with explicit VLM toggle or explicit Vision-tier routing.
    /// 3. Falls back to `ModelMetadataService` + offline `heuristicSupportsVision(modelID:)`.
    @MainActor
    static func supportsVision(
        provider: any TranslationProvider,
        modelID: String,
        metadataService: ModelMetadataService = .shared
    ) -> Bool {
        guard provider.category != .localCLI, provider.supportsVisionImageInput else { return false }
        if let slot = provider as? ModelSlotProvider, slot.inner.category == .localCLI {
            return false
        }
        if isExplicitVisionEnabled(for: provider) {
            return true
        }
        return supportsVision(modelID: modelID, metadataService: metadataService)
    }

    /// Returns whether `modelID` supports image/vision input.
    /// Uses `ModelMetadataService` when metadata is available, falling back to an offline
    /// curated model-family table so pre-flight checks work offline and immediately at launch.
    @MainActor
    static func supportsVision(
        modelID: String,
        metadataService: ModelMetadataService = .shared
    ) -> Bool {
        if let explicit = metadataService.meta(for: modelID)?.meta.supportsVision {
            return explicit
        }
        return heuristicSupportsVision(modelID: modelID)
    }

    /// Pure, Sendable heuristic check suitable for unit tests and offline fallback.
    /// Supports both cloud models and local Ollama/LM Studio VLM tags (P2-01).
    static func heuristicSupportsVision(modelID: String) -> Bool {
        let normalized = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        let afterSlash = normalized.components(separatedBy: "/").last ?? normalized
        // Strip Ollama/local quantization tag (e.g. `qwen2.5vl:7b-q4_K_M` -> `qwen2.5vl`).
        let bare = afterSlash.components(separatedBy: ":").first ?? afterSlash

        // Explicitly text-only models (check before broad family prefixes).
        let textOnlyMarkers = [
            "deepseek-chat",
            "deepseek-reasoner",
            "deepseek-r1",
            "deepseek-v3",
            "deepseek-v2",
            "deepseek-coder",
            "gpt-3.5",
            "o1-mini",
            "o3-mini",
            "codellama",
            "qwen-coder",
            "qwen2.5-coder",
            "qwen3-coder",
            "glm-4-flash",
            "glm-4-air",
            "glm-4-plus",
            "glm-4-long",
            "moonshot-v1",
            "yi-large",
            "mistral-7b",
            "mixtral",
        ]
        if textOnlyMarkers.contains(where: { bare.contains($0) }) {
            return false
        }

        // Known multimodal / vision-capable models (cloud + local Ollama/LM Studio VLMs).
        let visionMarkers = [
            "gpt-4o",
            "gpt-4.1",
            "gpt-4.5",
            "gpt-4-vision",
            "gpt-4-turbo",
            "gpt-5",
            "o4-mini",
            "claude-3",
            "claude-sonnet-4",
            "claude-opus-4",
            "claude-haiku-4",
            "claude-4",
            "gemini-1.5",
            "gemini-2",
            "gemini-2.5",
            "qwen-vl",
            "qwen2-vl",
            "qwen2vl",
            "qwen2.5-vl",
            "qwen2.5vl",
            "qwen3-vl",
            "qwen3vl",
            "qwen3.5",
            "gemma3",
            "gemma-3",
            "llama3.2-vision",
            "llama-3.2-vision",
            "granite3.2-vision",
            "moondream",
            "bakllava",
            "llava",
            "minicpm-v",
            "internvl",
            "smolvlm",
            "phi-3.5-vision",
            "phi-4-multimodal",
            "glm-4v",
            "glm-4.5v",
            "glm-4.6v",
            "pixtral",
            "vision",
            "-vl",
            "llama-4",
            "grok-2-vision",
            "grok-3",
            "grok-4",
            "kimi-k2.5",
            "openrouter/auto",
        ]
        if visionMarkers.contains(where: { normalized.contains($0) || bare.contains($0) }) {
            return true
        }
        if bare == "o1" || bare.hasPrefix("o1-") || bare == "o3" || bare.hasPrefix("o3-") {
            return true
        }
        return false
    }

    /// Finds all configured non-`.localCLI` LLM/custom providers in `registry` whose active model
    /// supports vision (via explicit VLM switch, metadata, or heuristic).
    @MainActor
    static func configuredVisionProviders(
        in registry: TranslationProviderRegistry,
        metadataService: ModelMetadataService = .shared
    ) -> [any TranslationProvider] {
        var candidates: [any TranslationProvider] = []
        var seenIDs = Set<String>()

        // Prefer enabled non-CLI slots first, then all configured non-CLI LLM/custom providers.
        let orderedPool: [any TranslationProvider] = registry.enabledSlots + registry.providers
        for provider in orderedPool {
            guard provider.category != .localCLI,
                  provider.acceptsMarkdownInput,
                  provider.supportsVisionImageInput,
                  provider.isConfigured
            else { continue }
            if let slot = provider as? ModelSlotProvider, slot.inner.category == .localCLI {
                continue
            }
            guard !seenIDs.contains(provider.id) else { continue }
            let model = modelID(for: provider)
            if supportsVision(provider: provider, modelID: model, metadataService: metadataService) {
                seenIDs.insert(provider.id)
                candidates.append(provider)
            }
        }
        return candidates
    }
}
