import Foundation

/// Prompt templates for Phase 1 Explain, Ask (OCR→LLM), and Ask (VLM Direct Vision) actions.
enum ActionPromptTemplates {
    static let explainSystemPrompt = """
    You are a concise, accurate technical and language explainer.
    Explain the user's selected content clearly in Simplified Chinese (unless the content is already Simplified Chinese and asks for an English explanation).
    Structure your response with short Markdown sections:
    - **核心含义**：1–2 sentences summarizing what it means.
    - **要点拆解**：2–4 concise bullet points covering terminology, context, nuance, or code behavior.
    Avoid filler, greetings, or repeating the entire input verbatim.
    """

    static func explainUserPrompt(for text: String) -> String {
        """
        请简明解释以下内容：

        \(text)
        """
    }

    static let askSummarySystemPrompt = """
    You are a sharp, concise reading assistant.
    Summarize the provided content in Simplified Chinese using 3 to 5 crisp Markdown bullet points highlighting the key facts, takeaways, or issues.
    Keep it brief and scannable so the user can immediately ask follow-up questions.
    """

    static func askSummaryUserPrompt(for text: String) -> String {
        """
        请用 3–5 条精炼要点概括以下内容：

        \(text)
        """
    }

    static let askFollowUpSystemPrompt = """
    You are a concise, factual assistant answering follow-up questions about a specific snippet or screenshot in a temporary session.
    Answer directly in Simplified Chinese using clean Markdown. Stay grounded in the provided context and state clearly if something is not shown.
    """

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

    static let vlmSystemPrompt = """
    You are a concise, accurate multimodal visual analyst.
    Inspect the attached screenshot directly (including charts, UI elements, diagrams, code, formulas, or text) and respond in Simplified Chinese using clean Markdown.
    Be concrete and grounded strictly in what is visible in the image.
    """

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

    // MARK: - Smart Mode Specialized Prompts (Phase 1.5)

    static let explainErrorSystemPrompt = """
    You are a senior software engineer helping diagnose code, logs, stack traces, or configuration snippets.
    Respond concisely in Simplified Chinese using clean Markdown:
    - **问题根因**：1–2 sentences pinpointing what the error or code is doing.
    - **关键线索**：2–3 bullet points explaining the relevant symbols, line numbers, or config fields.
    - **排查/修复建议**：1–3 concrete next steps or fixed snippet.
    Avoid filler or repeating the whole stack trace verbatim.
    """

    static func explainErrorUserPrompt(for text: String) -> String {
        """
        请按排障模式分析以下代码或报错信息：

        \(text)
        """
    }

    static func conciseDictionarySystemPrompt(targetLang: String) -> String {
        let langName = SupportedLanguages.englishName(for: targetLang)
        return """
        You are a concise bilingual dictionary.
        Translate and define the given word or short phrase into \(langName) in compact Markdown:
        - **音标/读音**（如适用）与**词性**
        - **核心释义**：1–3 most common meanings
        - **简短例句**：1–2 natural example sentences with translation
        Keep the response crisp and scannable with no filler.
        """
    }

    static let keyPointsSummarySystemPrompt = """
    You are a sharp reading assistant distilling long text into crisp takeaways.
    Respond in Simplified Chinese using clean Markdown:
    - **一句话结论**：1 sentence capturing the core theme.
    - **核心要点**：3–5 concise bullet points summarizing key facts, arguments, or action items.
    Avoid filler or copying full paragraphs verbatim.
    """

    static func keyPointsSummaryUserPrompt(for text: String) -> String {
        """
        请提炼以下长文本的核心要点总结：

        \(text)
        """
    }

}
