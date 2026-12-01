import Foundation

/// Per-request context carried into `TranslationProvider` implementations via `@TaskLocal`
/// without breaking the existing `TranslationProvider` protocol signature.
/// Unstructured `Task {}` inside providers inherits all active `@TaskLocal` values.
enum TranslationRequestContext {
    @TaskLocal static var sourceIsMarkdown = false

    /// Overrides the provider's default translation system prompt (used by Explain / Ask / VLM actions).
    @TaskLocal static var systemPromptOverride: String?

    /// Overrides the user message body sent to LLM providers (used by Ask follow-ups / VLM prompts).
    @TaskLocal static var userPromptOverride: String?

    /// Optional compressed image payload (JPEG bytes) for multimodal VLM requests.
    /// When non-nil, OpenAI-compatible and Anthropic providers attach an image content block.
    @TaskLocal static var imagePayload: Data?

    /// MIME type of `imagePayload` (defaults to `image/jpeg`).
    @TaskLocal static var imageMediaType: String = "image/jpeg"

    /// Optional per-request HTTP timeout override (e.g. 45s for VLM image requests).
    @TaskLocal static var timeoutIntervalOverride: TimeInterval?

    static let markdownPromptAddendum = """
    The input is Markdown. Preserve its structure and inline formatting in the translation. \
    Keep every image reference such as ![img-1](moepeek-attachment:img-1) exactly as written, in its original position.
    """
}

extension TranslationProvider {
    /// Fills `{targetLang}` and appends the Markdown instruction when the source is Markdown,
    /// or returns `TranslationRequestContext.systemPromptOverride` directly when set.
    func resolveSystemPrompt(template: String, targetLang: String) -> String {
        if let override = TranslationRequestContext.systemPromptOverride {
            return override
        }
        let effectiveTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ActionPromptTemplates.defaultTranslationSystemPrompt
            : template
        var prompt = effectiveTemplate.replacingOccurrences(
            of: "{targetLang}",
            with: SupportedLanguages.englishName(for: targetLang)
        )
        if TranslationRequestContext.sourceIsMarkdown {
            prompt += "\n\n" + TranslationRequestContext.markdownPromptAddendum
        }
        return prompt
    }

    /// Resolves the user message text, honoring `TranslationRequestContext.userPromptOverride`.
    func resolveUserText(_ text: String) -> String {
        TranslationRequestContext.userPromptOverride ?? text
    }

    /// LLM-style providers follow formatting instructions; machine translation APIs cannot.
    var acceptsMarkdownInput: Bool {
        category == .llm || category == .custom || category == .localCLI
    }

    /// Whether this provider accepts binary screenshot image payloads (`TranslationRequestContext.imagePayload`)
    /// in VLM Direct mode. Local ACP CLI providers are text-only in Phase 3 and must trigger `VisionGuardState`.
    var supportsVisionImageInput: Bool {
        category == .llm || category == .custom
    }
}
