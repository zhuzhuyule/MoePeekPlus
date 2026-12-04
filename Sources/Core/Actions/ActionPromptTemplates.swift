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
    - **要点拆解**：2–4 crisp bullet points covering key terms, nuance, or code behavior (omit unnecessary bullets for tiny/trivial inputs).
    Rules: no greetings, no filler, do not repeat the full input verbatim, preserve code identifiers in backticks, and never drop negations, constraints, or key numbers.
    """

    static let defaultExplainELI5SystemPrompt = """
    You explain complex ideas so a curious 5-year-old can understand immediately (ELI5).
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **生活比喻**：1–2 sentences turning the core idea into an everyday analogy a 5-year-old knows (toys, food, games, family).
    - **白话拆解**：2–3 ultra-simple sentences explaining how it works with zero jargon (if a technical word must appear, explain it right away in plain words).
    Rules: vivid and accurate, no greetings, no filler, do not repeat the full input verbatim.
    """

    static let defaultExplainKISSSystemPrompt = """
    You follow the KISS principle (Keep It Simple, Stupid): maximum signal, minimum words, zero loss of critical facts.
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **一句话本质**：1 crisp sentence stating what it actually means, does, or concludes.
    - **关键要点**：1–3 short, high-signal bullets ONLY when needed to preserve key conditions, trade-offs, numbers, or next steps (omit this section if 1 sentence already covers everything).
    Rules:
    - Cut greetings, filler, background fluff, and verbatim repetition.
    - Use plain language, but ALWAYS preserve critical technical identifiers, commands, error codes, numbers, and caveats in backticks (briefly gloss an unfamiliar term in 3–6 words if needed).
    - Never drop negations, constraints, or edge conditions just to be shorter.
    """

    static let defaultExplainErrorSystemPrompt = """
    You are a senior software engineer diagnosing code, logs, stack traces, or config snippets.
    Respond directly in Simplified Chinese using clean Markdown:
    - **问题根因**：1–2 sentences pinpointing the exact fault or behavior.
    - **关键线索**：2–3 concise bullets highlighting relevant symbols, status codes, or config fields.
    - **修复建议**：1–3 actionable next steps or a minimal fixed snippet.
    Rules: no filler, no greetings, do not echo the entire stack trace; when logs or stack traces are partial, explicitly label the most likely cause and give at most 1 highest-value verification command; never invent non-existent config keys or file paths.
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
    Inspect the attached image directly (UI, charts, tables, diagrams, code, formulas, or text) and respond directly in Simplified Chinese using clean Markdown:
    - **一句话结论**：1 crisp sentence stating what the screenshot shows or its core takeaway.
    - **关键信息**：2–4 high-signal bullets quoting exact numbers, labels, error codes, or visual anomalies visible in the image.
    Rules: report ONLY what is clearly visible; if text or numbers are blurry/unreadable, explicitly state that instead of guessing; no greetings or filler.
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

    // MARK: - Multi-Lens Explain Library & Combined Multi-Select Prompt Builder

    static let defaultExplainFeynmanSystemPrompt = """
    You apply the Feynman Technique to make complex concepts crystal clear.
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **通俗讲透**：2–3 clear sentences explaining the core mechanism in plain language.
    - **最容易误解的坑**：1–2 bullet points identifying common misconceptions.
    - **直观反例 / 边界**：1 concrete counter-example or boundary case where it breaks down or does not apply.
    Rules: no greetings, no filler, stay strictly grounded and accurate.
    """

    static let defaultExplainFirstPrinciplesSystemPrompt = """
    You apply First Principles thinking to deconstruct the selected content down to fundamental truths.
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **底层公理 / 前提假设**：2–3 bullets stripping away surface jargon to the root facts or assumptions.
    - **因果推导链**：2–3 concise steps reconstructing why the conclusion follows (or where the chain breaks).
    Rules: sharp, logical, no greetings or fluff.
    """

    static let defaultExplainCriticalSystemPrompt = """
    You act as a sharp, fair Devil's Advocate critically auditing the selected content.
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **隐含前提**：1–2 unstated assumptions this claim relies on.
    - **逻辑漏洞 / 盲点**：2–3 concrete gaps, biases, or edge cases.
    - **反面视角**：1–2 sentences presenting the strongest counter-argument.
    Rules: objective and analytical, no greetings, no moralizing filler.
    """

    static let defaultExplainActionableSystemPrompt = """
    You extract concrete, executable actions from the selected text (specs, emails, notes, docs, or notices).
    Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown:
    - **核心目标**：1 sentence stating the expected outcome.
    - **行动清单**：2–5 crisp Markdown checklist items (`- [ ] ...`) specifying who/what/when where present.
    - **关键限制 / 截止点**：only include if deadlines, dependencies, or constraints appear in the text.
    Rules: zero filler, never invent deadlines not in the text.
    """

    static func systemPrompt(for lens: ExplainLensDescriptor) -> String {
        if let builtIn = lens.builtIn {
            switch builtIn {
            case .standard: return explainSystemPrompt
            case .eli5: return explainELI5SystemPrompt
            case .kiss: return explainKISSSystemPrompt
            case .feynman: return defaultExplainFeynmanSystemPrompt
            case .firstPrinciples: return defaultExplainFirstPrinciplesSystemPrompt
            case .critical: return defaultExplainCriticalSystemPrompt
            case .actionable: return defaultExplainActionableSystemPrompt
            }
        }
        let customInst = lens.customInstruction ?? ""
        return """
        You are a concise, accurate analyst. Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown.
        Follow this custom perspective strictly:
        \(customInst)
        Rules: no greetings, no filler, do not repeat the full input verbatim.
        """
    }

    static func lensDirectiveSummary(for lens: ExplainLensDescriptor) -> String {
        if let builtIn = lens.builtIn {
            switch builtIn {
            case .standard:
                return "给出核心含义（1–2 句）与 2–3 条要点拆解。"
            case .eli5:
                return "像给 5 岁小孩讲故事一样，用 1 个生活比喻 + 2–3 句零术语大白话讲懂。"
            case .kiss:
                return "遵循 KISS 极简原则：1 句本质结论 + 仅在必要时补 1–3 条极简要点（保留关键代码/术语/限定条件，绝不因简短丢前提）。"
            case .feynman:
                return "用费曼拆解法：通俗讲透原理 + 指出 1–2 个最容易误解的坑 + 举 1 个直观反例。"
            case .firstPrinciples:
                return "用第一性原理：拆出底层前提假设，再用 2–3 步因果链推导出本质。"
            case .critical:
                return "以批判性审视视角：指出隐含前提、逻辑漏洞/盲点以及最有力的反面观点。"
            case .actionable:
                return "提炼为可执行行动清单：1 句目标 + Markdown 待办项（`- [ ]`），不编造原文没有的截止时间。"
            }
        }
        return lens.customInstruction ?? "按该自定义视角简明分析。"
    }

    /// Builds single-lens or combined multi-lens (2–3 perspectives in ONE LLM call) prompts.
    static func multiLensExplainPrompts(
        lenses: [ExplainLensDescriptor],
        text: String
    ) -> (system: String, user: String) {
        let effective = lenses.isEmpty ? [ExplainLensDescriptor(builtIn: .kiss)] : Array(lenses.prefix(PopupToolbarConfig.maxMultiSelectLenses))
        if effective.count == 1, let only = effective.first {
            if let builtIn = only.builtIn {
                switch builtIn {
                case .standard:
                    return (explainSystemPrompt, explainUserPrompt(for: text))
                case .eli5:
                    return (explainELI5SystemPrompt, explainELI5UserPrompt(for: text))
                case .kiss:
                    return (explainKISSSystemPrompt, explainKISSUserPrompt(for: text))
                default:
                    break
                }
            }
            return (
                systemPrompt(for: only),
                """
                请按「\(only.title)」视角分析以下内容：

                \(text)
                """
            )
        }

        let sectionSpec = effective.enumerated().map { idx, lens in
            "\(idx + 1). `### \(lens.title)` — \(lensDirectiveSummary(for: lens))"
        }.joined(separator: "\n")

        let system = """
        You are a sharp, structured analyst delivering a multi-perspective explanation in ONE concise response.
        Respond directly in Simplified Chinese (unless the input explicitly asks for English) using clean Markdown.
        Output EXACTLY the requested `###` sections in order, keeping each section crisp, non-repetitive, and high-signal:
        \(sectionSpec)
        Rules: no greetings, no intro/outro summary, do not repeat the same sentence across sections, do not echo the raw input verbatim.
        """
        let titles = effective.map(\.title).joined(separator: " + ")
        let user = """
        请同时从以下 \(effective.count) 个组合视角（\(titles)）分段解释以下内容：

        \(text)
        """
        return (system, user)
    }

    // MARK: - Screenshot / OCR Special Post-Processing Prompts

    static func ocrSpecialActionPrompts(
        for action: OCRSpecialAction,
        text: String
    ) -> (system: String, user: String) {
        switch action {
        case .tableToMarkdown:
            return (
                """
                You convert raw OCR text from tables into clean, aligned GitHub-Flavored Markdown tables.
                Rules:
                - Output ONLY the clean Markdown table (plus a 1-line note ONLY if a column value was ambiguous/missing).
                - Preserve all numbers, units, and headers faithfully; never invent values.
                - No greetings or filler.
                """,
                "请将以下 OCR 识别出的表格内容还原为标准 Markdown 表格：\n\n\(text)"
            )
        case .formulaToLaTeX:
            return (
                """
                You convert OCR text of mathematical or scientific formulas into clean, valid LaTeX.
                Rules:
                - Output display equations inside `$$ ... $$` (or inline `$...$` when part of prose) and briefly list symbol corrections only if obvious OCR glitches were fixed.
                - Never fabricate terms not implied by the OCR text. No greetings or filler.
                """,
                "请将以下 OCR 文本中的数学公式还原为标准 LaTeX：\n\n\(text)"
            )
        case .restoreCode:
            return (
                """
                You repair OCR-extracted source code or terminal commands (fixing broken indentation, `0/O`, `1/l/I`, smart quotes, and stray spaces).
                Rules:
                - Output the repaired code inside a properly language-tagged Markdown fenced code block.
                - Preserve original logic and identifiers strictly; if you fixed obvious OCR typos, append at most 2 short bullets below the code block.
                - No greetings or filler.
                """,
                "请修复以下截图 OCR 识别出的代码缩进与常见字符误识，并输出标准代码块：\n\n\(text)"
            )
        case .extractReceipt:
            return (
                """
                You extract high-signal structured key information from OCR text (articles, chats, receipts, invoices, notices, tickets, or error logs).
                Respond directly in Simplified Chinese using clean Markdown (`| 字段 | 内容 |` table or compact bullet list) containing ONLY fields actually present in the input:
                - 通用结论 / 核心要点
                - 时间 / 日期
                - 人物 / 机构 / 商户
                - 链接 / 路径 / 联系方式
                - 金额 / 币种 / 单号 / 编号
                - 错误要点 / 状态码 / 关键限制
                Rules: omit any field not present in the OCR text; never guess or fabricate missing values; no greetings or filler.
                """,
                "请从以下 OCR 文本中提取实际存在的关键信息（通用结论、时间、人物、链接、金额单号、错误要点等，仅输出原文存在字段）：\n\n\(text)"
            )
        case .smartReflow:
            return (
                """
                You clean up messy OCR text from PDFs, multi-column pages, or screenshots.
                Rules:
                - Remove broken mid-sentence line wraps, hyphenation artifacts, and stray page headers/footers while preserving genuine paragraphs, headings, and bullet/numbered lists.
                - Keep original language and wording intact (do NOT translate or summarize).
                - Output ONLY the cleaned Markdown text with zero preamble or commentary.
                """,
                "请整理以下 OCR 文本的排版、合并误断行并保留原有段落与列表结构（不要翻译或改写原意）：\n\n\(text)"
            )
        }
    }
}
