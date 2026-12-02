import Defaults
import Foundation

/// Identifies every built-in action system prompt that can be edited or reset in Settings.
enum BuiltInActionPromptKind: String, CaseIterable, Identifiable, Sendable {
    case explain
    case explainELI5
    case explainKISS
    case explainError
    case askSummary
    case askFollowUp
    case vlm
    case conciseDictionary
    case keyPointsSummary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .explain: return String(localized: "通用解释")
        case .explainELI5: return String(localized: "ELI5 解释（5岁听懂）")
        case .explainKISS: return String(localized: "KISS 极简解释")
        case .explainError: return String(localized: "代码 / 报错排障")
        case .askSummary: return String(localized: "询问 · 初始摘要")
        case .askFollowUp: return String(localized: "询问 · 多轮追问")
        case .vlm: return String(localized: "VLM 截图直识")
        case .conciseDictionary: return String(localized: "单词 / 短语查词")
        case .keyPointsSummary: return String(localized: "长文核心要点")
        }
    }

    var hint: String {
        switch self {
        case .explain:
            return String(localized: "划词或 OCR 文本的「解释」动作。")
        case .explainELI5:
            return String(localized: "用生活比喻和零术语大白话讲懂复杂概念，适合快速理解陌生领域。")
        case .explainKISS:
            return String(localized: "遵循 KISS 原则剥离废话，一句话点破本质 + 极简核心要点。")
        case .explainError:
            return String(localized: "智能模式识别到代码、日志或报错堆栈时的排障解释。")
        case .askSummary:
            return String(localized: "进入「询问」槽位时的首轮精炼摘要。")
        case .askFollowUp:
            return String(localized: "在「询问」临时会话中继续追问时的系统指令。")
        case .vlm:
            return String(localized: "多模态视觉模型直接分析截图与图表时的系统指令。")
        case .conciseDictionary:
            return String(localized: "短词查词模式，支持 {targetLang} 目标语言占位符。")
        case .keyPointsSummary:
            return String(localized: "智能模式识别到长文时的要点提炼。")
        }
    }

    var supportsTargetLangPlaceholder: Bool {
        self == .conciseDictionary
    }

    var defaultPrompt: String {
        switch self {
        case .explain:
            return ActionPromptTemplates.defaultExplainSystemPrompt
        case .explainELI5:
            return ActionPromptTemplates.defaultExplainELI5SystemPrompt
        case .explainKISS:
            return ActionPromptTemplates.defaultExplainKISSSystemPrompt
        case .explainError:
            return ActionPromptTemplates.defaultExplainErrorSystemPrompt
        case .askSummary:
            return ActionPromptTemplates.defaultAskSummarySystemPrompt
        case .askFollowUp:
            return ActionPromptTemplates.defaultAskFollowUpSystemPrompt
        case .vlm:
            return ActionPromptTemplates.defaultVLMSystemPrompt
        case .conciseDictionary:
            return ActionPromptTemplates.defaultConciseDictionarySystemPrompt
        case .keyPointsSummary:
            return ActionPromptTemplates.defaultKeyPointsSummarySystemPrompt
        }
    }
}

/// Canonical system & user prompt templates for Translation, Explain, Ask, VLM, and Smart Mode actions.
enum ActionPromptTemplates {
    // MARK: - Unified Default Translation System Prompt

    /// Shared default system prompt across OpenAI-compatible, Anthropic, Ollama, and LM Studio providers.
    /// Keeps `{targetLang}` placeholder and enforces clean translation-only output.
    static let defaultTranslationSystemPrompt = """
    You are a precise, natural translator. Translate the user's text into {targetLang}.
    Rules:
    - Output ONLY the translation. Do not add greetings, explanations, notes, or surrounding quotation marks.
    - Preserve original paragraph structure, line breaks, Markdown formatting, code blocks, inline code, URLs, and placeholders.
    - Keep technical identifiers, API names, and proper nouns accurate and natural for {targetLang}.
    """

    // MARK: - Built-in Default Action System Prompts

    static let defaultExplainSystemPrompt = """
    You are a concise, accurate technical and language explainer.
    Explain the selected content directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **核心含义**：1–2 sentences stating what it means or does.
    - **要点拆解**：2–4 crisp bullet points covering key terms, nuance, or code behavior.
    Rules: no greetings, no filler, do not repeat the full input verbatim, preserve code identifiers in backticks.
    """

    static let defaultExplainELI5SystemPrompt = """
    You explain complex ideas so a curious 5-year-old can understand immediately (ELI5).
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **生活比喻**：1–2 sentences turning the core idea into an everyday analogy a 5-year-old knows (toys, food, games, family).
    - **白话拆解**：2–3 ultra-simple sentences explaining how it works with zero jargon (if a technical word must appear, explain it right away in plain words).
    Rules: vivid and accurate, no greetings, no filler, do not repeat the full input verbatim.
    """

    static let defaultExplainKISSSystemPrompt = """
    You follow the KISS principle (Keep It Simple, Stupid) to distill any content to its bare-bones core.
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **一句话本质**：1 crisp sentence stating the core point as simply as possible.
    - **核心要点**：2–3 ultra-short bullet points (each concise and high-signal) capturing only what truly matters.
    Rules: zero jargon, zero background fluff, zero greetings, cut every unnecessary word.
    """

    static let defaultExplainErrorSystemPrompt = """
    You are a senior software engineer diagnosing code, logs, stack traces, or config snippets.
    Respond directly in Simplified Chinese using clean Markdown:
    - **问题根因**：1–2 sentences pinpointing the exact fault or behavior.
    - **关键线索**：2–3 concise bullets highlighting relevant symbols, status codes, or config fields.
    - **修复建议**：1–3 actionable next steps or a minimal fixed snippet.
    Rules: no filler, no greetings, do not echo the entire stack trace.
    """

    static let defaultAskSummarySystemPrompt = """
    You are a sharp, concise reading assistant.
    Summarize the content directly in Simplified Chinese as 3–5 scannable Markdown bullet points capturing core facts, conclusions, or issues.
    Rules: no preamble, no closing remarks, stay strictly grounded in the provided text.
    """

    static let defaultAskFollowUpSystemPrompt = """
    You are a concise, factual assistant answering follow-up questions in a temporary session about a snippet or screenshot.
    Respond directly in Simplified Chinese using clean Markdown.
    Rules: stay strictly grounded in the provided context, explicitly note when a detail is missing, no greetings or filler.
    """

    static let defaultVLMSystemPrompt = """
    You are a concise, accurate visual analyst.
    Inspect the attached image directly (UI, charts, tables, diagrams, code, formulas, or text) and respond in Simplified Chinese using clean Markdown.
    Rules: report only what is clearly visible, quote key numbers/labels accurately, avoid speculation or filler.
    """

    static let defaultConciseDictionarySystemPrompt = """
    You are a concise bilingual dictionary.
    Translate and define the given word or short phrase into {targetLang} using compact Markdown:
    - **音标 / 词性**：phonetics (when applicable) and part of speech.
    - **核心释义**：1–3 most common meanings.
    - **简短例句**：1–2 natural example sentences with translation.
    Rules: crisp and scannable, no greetings or filler.
    """

    static let defaultKeyPointsSummarySystemPrompt = """
    You are a sharp reading assistant distilling long text into high-signal takeaways.
    Respond directly in Simplified Chinese using clean Markdown:
    - **一句话结论**：1 sentence capturing the central thesis.
    - **核心要点**：3–5 concise bullet points covering key facts, arguments, or action items.
    Rules: no filler, no verbatim paragraph copying.
    """

    // MARK: - Persistence & Runtime Resolution

    /// Returns the active system prompt for a built-in action, honoring user overrides
    /// and automatically falling back to the built-in default when unset or blank.
    static func effectiveSystemPrompt(
        for kind: BuiltInActionPromptKind,
        targetLang: String? = nil,
        overrides: [String: String]? = nil
    ) -> String {
        let store = overrides ?? Defaults[.customActionSystemPrompts]
        let rawTemplate: String
        if let custom = store[kind.rawValue],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            rawTemplate = custom
        } else {
            rawTemplate = kind.defaultPrompt
        }

        if let targetLang {
            return rawTemplate.replacingOccurrences(
                of: "{targetLang}",
                with: SupportedLanguages.englishName(for: targetLang)
            )
        }
        return rawTemplate
    }

    static func editablePromptText(for kind: BuiltInActionPromptKind) -> String {
        if let custom = Defaults[.customActionSystemPrompts][kind.rawValue],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return custom
        }
        return kind.defaultPrompt
    }

    static func isCustomized(_ kind: BuiltInActionPromptKind) -> Bool {
        guard let custom = Defaults[.customActionSystemPrompts][kind.rawValue] else {
            return false
        }
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && custom != kind.defaultPrompt
    }

    static var hasAnyCustomization: Bool {
        BuiltInActionPromptKind.allCases.contains { isCustomized($0) }
    }

    static func setCustomPrompt(_ text: String, for kind: BuiltInActionPromptKind) {
        var dict = Defaults[.customActionSystemPrompts]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || text == kind.defaultPrompt {
            dict.removeValue(forKey: kind.rawValue)
        } else {
            dict[kind.rawValue] = text
        }
        Defaults[.customActionSystemPrompts] = dict
    }

    static func resetCustomPrompt(for kind: BuiltInActionPromptKind) {
        var dict = Defaults[.customActionSystemPrompts]
        dict.removeValue(forKey: kind.rawValue)
        Defaults[.customActionSystemPrompts] = dict
    }

    static func resetAllCustomPrompts() {
        Defaults[.customActionSystemPrompts] = [:]
    }

    // MARK: - Runtime Accessors (used by TranslationCoordinator)

    static var explainSystemPrompt: String {
        effectiveSystemPrompt(for: .explain)
    }

    static func explainUserPrompt(for text: String) -> String {
        """
        请简明解释以下内容：

        \(text)
        """
    }

    static var explainELI5SystemPrompt: String {
        effectiveSystemPrompt(for: .explainELI5)
    }

    static func explainELI5UserPrompt(for text: String) -> String {
        """
        请用给 5 岁小孩也能立刻听懂的生活比喻和大白话解释以下内容：

        \(text)
        """
    }

    static var explainKISSSystemPrompt: String {
        effectiveSystemPrompt(for: .explainKISS)
    }

    static func explainKISSUserPrompt(for text: String) -> String {
        """
        请用 KISS 极简原则（去废话、直击核心）解释以下内容：

        \(text)
        """
    }

    static var askSummarySystemPrompt: String {
        effectiveSystemPrompt(for: .askSummary)
    }

    static func askSummaryUserPrompt(for text: String) -> String {
        """
        请用 3–5 条精炼要点概括以下内容：

        \(text)
        """
    }

    static var askFollowUpSystemPrompt: String {
        effectiveSystemPrompt(for: .askFollowUp)
    }

    static func askFollowUpUserPrompt(
        sourceText: String,
        history: [(question: String, answer: String)],
        question: String
    ) -> String {
        var parts: [String] = []
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("【原始内容】\n\(sourceText)")
        }
        if !history.isEmpty {
            let formatted = history.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            parts.append("【本轮对话上下文】\n\(formatted)")
        }
        parts.append("【追问】\n\(question)")
        return parts.joined(separator: "\n\n")
    }

    static var vlmSystemPrompt: String {
        effectiveSystemPrompt(for: .vlm)
    }

    static let vlmInitialUserPrompt = """
    请直接分析这张截图，用 3–5 条精炼要点概括图中的核心信息、关键数据或界面内容。
    """

    static func vlmFollowUpUserPrompt(
        history: [(question: String, answer: String)],
        question: String
    ) -> String {
        var parts: [String] = []
        if !history.isEmpty {
            let formatted = history.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            parts.append("【本轮对话上下文】\n\(formatted)")
        }
        parts.append("【基于截图的追问】\n\(question)")
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Smart Mode Specialized Prompts

    static var explainErrorSystemPrompt: String {
        effectiveSystemPrompt(for: .explainError)
    }

    static func explainErrorUserPrompt(for text: String) -> String {
        """
        请按排障模式分析以下代码或报错信息：

        \(text)
        """
    }

    static func conciseDictionarySystemPrompt(targetLang: String) -> String {
        effectiveSystemPrompt(for: .conciseDictionary, targetLang: targetLang)
    }

    static var keyPointsSummarySystemPrompt: String {
        effectiveSystemPrompt(for: .keyPointsSummary)
    }

    static func keyPointsSummaryUserPrompt(for text: String) -> String {
        """
        请提炼以下长文本的核心要点总结：

        \(text)
        """
    }
}
