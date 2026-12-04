import Foundation

/// Trigger origin passed into `SmartIntentRouter` to distinguish screenshot OCR vs text selection.
enum SmartTriggerSource: String, Sendable, Equatable, Codable {
    case screenshot
    case selection
}

/// Prompt specialization selected by `SmartIntentRouter` or explicitly chosen by the user.
enum SmartPromptStyle: String, Sendable, Equatable, Codable {
    case standard
    case explainError
    case conciseDictionary
    case keyPointsSummary
    /// Explain Like I'm 5 — everyday analogy + jargon-free plain talk.
    case eli5
    /// Keep It Simple, Stupid — one-sentence essence + ultra-short core bullets.
    case kiss

    /// Interactive explanation styles surfaced in the Explain popup switcher.
    static let explainPickerStyles: [SmartPromptStyle] = [.standard, .eli5, .kiss]

    var explainPickerTitle: String {
        switch self {
        case .eli5: String(localized: "ELI5 · 5岁听懂")
        case .kiss: String(localized: "KISS · 极简")
        default: String(localized: "标准")
        }
    }

    var explainPickerShortTitle: String {
        switch self {
        case .eli5: "ELI5"
        case .kiss: "KISS"
        default: String(localized: "标准")
        }
    }

    var explainPickerTooltip: String {
        switch self {
        case .eli5: String(localized: "像给 5 岁小孩讲故事一样，用生活比喻讲懂核心原理")
        case .kiss: String(localized: "KISS 极简解释：去掉一切废话，一句话直击本质")
        default: String(localized: "常规简明解释（核心含义 + 要点拆解）")
        }
    }

    /// Maps any prompt style to the highlighted tab in the 3-way Explain style bar.
    var normalizedExplainPickerStyle: SmartPromptStyle {
        switch self {
        case .eli5: .eli5
        case .kiss: .kiss
        default: .standard
        }
    }
}

/// High-level category of the frontmost app used for optional context fine-tuning.
enum FrontmostAppCategory: String, Sendable, Equatable {
    case developer
    case reader
    case neutral
}

/// Pure, `Sendable` configuration snapshot for `SmartIntentRouter`.
struct SmartIntentConfig: Sendable, Equatable {
    var isEnabled: Bool
    var foreignLanguageThreshold: Double
    var useFrontmostAppContext: Bool
    var targetLanguage: String

    init(
        isEnabled: Bool = true,
        foreignLanguageThreshold: Double = 0.80,
        useFrontmostAppContext: Bool = true,
        targetLanguage: String = "zh-Hans"
    ) {
        self.isEnabled = isEnabled
        self.foreignLanguageThreshold = min(max(foreignLanguageThreshold, 0.60), 0.95)
        self.useFrontmostAppContext = useFrontmostAppContext
        self.targetLanguage = targetLanguage
    }
}

/// Script breakdown of effective characters (punctuation, whitespace, and digits excluded).
struct ScriptBreakdown: Sendable, Equatable {
    let cjkHanCount: Int
    let kanaCount: Int
    let hangulCount: Int
    let latinCount: Int
    let otherLetterCount: Int

    var totalEffectiveLetters: Int {
        cjkHanCount + kanaCount + hangulCount + latinCount + otherLetterCount
    }
}

/// Deterministic routing output (< 5ms, pure local, zero network).
struct SmartIntentDecision: Sendable, Equatable {
    let recommendedSlot: PopupActionSlot
    let promptStyle: SmartPromptStyle
    let suggestVLMDirect: Bool
    let foreignCharacterRatio: Double
    let isCodeOrError: Bool
    let appCategory: FrontmostAppCategory
    let effectiveCharacterCount: Int
    let reason: String
}

/// Pure local (< 5ms) intent router deciding the optimal default action slot and prompt style
/// for screenshot OCR and text selection triggers.
enum SmartIntentRouter {
    // MARK: - App Bundle Classification

    private static let developerBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.apple.dt.xcode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "dev.zed.zed",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.github.atom",
        "com.panic.nova",
        "co.zeit.hyper",
        "com.qvacua.vimr",
    ]

    private static let readerBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.google.chrome",
        "company.thebrowser.browser", // Arc
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "com.apple.preview",
        "com.apple.ibooksx",
        "com.readdle.pdfexpert-mac",
        "notion.id",
        "md.obsidian",
        "com.reederapp.5.macos",
        "net.shinyfrog.bear",
        "com.apple.notes",
        "com.kagi.kagimacos",
        "com.vivaldi.vivaldi",
        "net.sourceforge.skim-app.skim",
    ]

    static func classifyApp(bundleID: String?) -> FrontmostAppCategory {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .neutral
        }
        let lower = raw.lowercased()
        if developerBundleIDs.contains(lower) || lower.hasPrefix("com.jetbrains.") {
            return .developer
        }
        if readerBundleIDs.contains(lower) {
            return .reader
        }
        return .neutral
    }

    // MARK: - Main Entry

    static func route(
        text: String,
        source: SmartTriggerSource,
        config: SmartIntentConfig = SmartIntentConfig(),
        frontmostBundleID: String? = nil
    ) -> SmartIntentDecision {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCount = countEffectiveCharacters(trimmed)
        let appCategory = config.useFrontmostAppContext ? classifyApp(bundleID: frontmostBundleID) : .neutral
        let isCodeOrError = detectCodeOrError(trimmed)
        let foreignRatio = foreignCharacterRatio(in: trimmed, targetLanguage: config.targetLanguage)

        guard config.isEnabled else {
            let fallbackSlot: PopupActionSlot = source == .screenshot ? .pureOCR : .translate
            return SmartIntentDecision(
                recommendedSlot: fallbackSlot,
                promptStyle: .standard,
                suggestVLMDirect: false,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: isCodeOrError,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: "smart_mode_disabled"
            )
        }

        switch source {
        case .screenshot:
            return routeScreenshot(
                text: trimmed,
                effectiveCount: effectiveCount,
                foreignRatio: foreignRatio,
                isCodeOrError: isCodeOrError,
                appCategory: appCategory,
                config: config
            )

        case .selection:
            return routeSelection(
                text: trimmed,
                effectiveCount: effectiveCount,
                foreignRatio: foreignRatio,
                isCodeOrError: isCodeOrError,
                appCategory: appCategory,
                config: config
            )
        }
    }

    // MARK: - Screenshot Routing

    private static func routeScreenshot(
        text: String,
        effectiveCount: Int,
        foreignRatio: Double,
        isCodeOrError: Bool,
        appCategory: FrontmostAppCategory,
        config: SmartIntentConfig
    ) -> SmartIntentDecision {
        // 1. Pure chart / icon / image-only screenshot (< 2 effective chars) -> Ask + VLM direct banner
        if effectiveCount < 2 {
            return SmartIntentDecision(
                recommendedSlot: .ask,
                promptStyle: .standard,
                suggestVLMDirect: true,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: false,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: "screenshot_empty_or_chart"
            )
        }

        // 2. Code / error / stack trace -> Explain (troubleshooting mode), even if mostly English
        if isCodeOrError {
            return SmartIntentDecision(
                recommendedSlot: .explain,
                promptStyle: .explainError,
                suggestVLMDirect: false,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: true,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: "screenshot_code_or_error"
            )
        }

        // 3. Threshold with optional frontmost app context tuning
        var effectiveThreshold = config.foreignLanguageThreshold
        if appCategory == .reader {
            effectiveThreshold = max(0.55, effectiveThreshold - 0.10)
        } else if appCategory == .developer {
            // In IDE/Terminal, borderline mixed technical text favors explain/copy over translation
            if foreignRatio >= effectiveThreshold - 0.10,
               foreignRatio < min(0.95, effectiveThreshold + 0.08),
               looksLikeTechnicalIdentifierOrCommand(text)
            {
                return SmartIntentDecision(
                    recommendedSlot: .explain,
                    promptStyle: .standard,
                    suggestVLMDirect: false,
                    foreignCharacterRatio: foreignRatio,
                    isCodeOrError: false,
                    appCategory: appCategory,
                    effectiveCharacterCount: effectiveCount,
                    reason: "screenshot_dev_context_explain"
                )
            }
            effectiveThreshold = min(0.95, effectiveThreshold + 0.08)
        }

        if foreignRatio >= effectiveThreshold {
            return SmartIntentDecision(
                recommendedSlot: .translate,
                promptStyle: .standard,
                suggestVLMDirect: false,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: false,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: "screenshot_foreign_translate"
            )
        }

        // 4. Target-language dominant screenshot -> Pure OCR (do not waste a translate call)
        return SmartIntentDecision(
            recommendedSlot: .pureOCR,
            promptStyle: .standard,
            suggestVLMDirect: false,
            foreignCharacterRatio: foreignRatio,
            isCodeOrError: false,
            appCategory: appCategory,
            effectiveCharacterCount: effectiveCount,
            reason: "screenshot_target_pure_ocr"
        )
    }

    // MARK: - Selection Routing

    private static func routeSelection(
        text: String,
        effectiveCount: Int,
        foreignRatio: Double,
        isCodeOrError: Bool,
        appCategory: FrontmostAppCategory,
        config: SmartIntentConfig
    ) -> SmartIntentDecision {
        // 1. Code / error / stack trace -> Explain troubleshooting mode
        if isCodeOrError {
            return SmartIntentDecision(
                recommendedSlot: .explain,
                promptStyle: .explainError,
                suggestVLMDirect: false,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: true,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: "selection_code_or_error"
            )
        }

        // 2. Developer app fine-tuning on code identifiers / CLI snippets / borderline ratios
        var effectiveThreshold = config.foreignLanguageThreshold
        if appCategory == .reader {
            effectiveThreshold = max(0.55, effectiveThreshold - 0.10)
        } else if appCategory == .developer {
            if looksLikeTechnicalIdentifierOrCommand(text) {
                return SmartIntentDecision(
                    recommendedSlot: .explain,
                    promptStyle: .standard,
                    suggestVLMDirect: false,
                    foreignCharacterRatio: foreignRatio,
                    isCodeOrError: false,
                    appCategory: appCategory,
                    effectiveCharacterCount: effectiveCount,
                    reason: "selection_dev_identifier_explain"
                )
            }
            effectiveThreshold = min(0.95, effectiveThreshold + 0.08)
        }

        // 3. Foreign-language dominant -> Translate (1–2 words switch to concise dictionary prompt)
        if foreignRatio >= effectiveThreshold {
            let wordCount = countForeignWords(text)
            let style: SmartPromptStyle = (1...2).contains(wordCount) && !text.contains("\n") && effectiveCount <= 40
                ? .conciseDictionary
                : .standard
            return SmartIntentDecision(
                recommendedSlot: .translate,
                promptStyle: style,
                suggestVLMDirect: false,
                foreignCharacterRatio: foreignRatio,
                isCodeOrError: false,
                appCategory: appCategory,
                effectiveCharacterCount: effectiveCount,
                reason: style == .conciseDictionary ? "selection_foreign_dictionary" : "selection_foreign_translate"
            )
        }

        // 4. Target-language dominant -> Explain (> 150 effective chars switch to key-points summary)
        let style: SmartPromptStyle = effectiveCount > 150 ? .keyPointsSummary : .standard
        return SmartIntentDecision(
            recommendedSlot: .explain,
            promptStyle: style,
            suggestVLMDirect: false,
            foreignCharacterRatio: foreignRatio,
            isCodeOrError: false,
            appCategory: appCategory,
            effectiveCharacterCount: effectiveCount,
            reason: style == .keyPointsSummary ? "selection_target_summary" : "selection_target_explain"
        )
    }

    // MARK: - Script & Language Ratio Analysis

    /// Counts non-whitespace, non-punctuation effective characters (letters + digits).
    static func countEffectiveCharacters(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar) {
                count += 1
            }
        }
        return count
    }

    /// Breaks down effective letters into script buckets (filtering whitespace, punctuation, and digits).
    static func analyzeScripts(_ text: String) -> ScriptBreakdown {
        var cjkHan = 0
        var kana = 0
        var hangul = 0
        var latin = 0
        var other = 0

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0x20000...0x2A6DF).contains(v)
            {
                cjkHan += 1
            } else if (0x3040...0x309F).contains(v)
                || (0x30A0...0x30FF).contains(v)
                || (0xFF66...0xFF9D).contains(v)
            {
                kana += 1
            } else if (0xAC00...0xD7AF).contains(v)
                || (0x1100...0x11FF).contains(v)
                || (0x3130...0x318F).contains(v)
            {
                hangul += 1
            } else if (0x0041...0x005A).contains(v)
                || (0x0061...0x007A).contains(v)
                || (0x00C0...0x024F).contains(v)
                || (0x1E00...0x1EFF).contains(v)
            {
                latin += 1
            } else if scalar.properties.isAlphabetic {
                other += 1
            }
        }

        return ScriptBreakdown(
            cjkHanCount: cjkHan,
            kanaCount: kana,
            hangulCount: hangul,
            latinCount: latin,
            otherLetterCount: other
        )
    }

    /// Computes ratio of non-target-language effective characters (`0.0...1.0`),
    /// combining Unicode script analysis with `LanguageDetector` for same-script language pairs.
    static func foreignCharacterRatio(in text: String, targetLanguage: String) -> Double {
        let breakdown = analyzeScripts(text)
        let total = breakdown.totalEffectiveLetters
        guard total > 0 else { return 0.0 }

        let targetBase = normalizedLanguageBase(targetLanguage)

        switch targetBase {
        case "zh":
            // If Japanese Kana is present, treat Kana + Han as Japanese (non-Chinese) when Kana is significant.
            if breakdown.kanaCount > 0 {
                let detected = LanguageDetector.detectWithConfidence(text, threshold: 0.35).language
                if detected == "ja" || Double(breakdown.kanaCount) / Double(max(1, breakdown.cjkHanCount + breakdown.kanaCount)) >= 0.15 {
                    return 1.0
                }
            }
            let foreignCount = total - breakdown.cjkHanCount
            return Double(foreignCount) / Double(total)

        case "ja":
            let targetCount = breakdown.kanaCount + breakdown.cjkHanCount
            if breakdown.kanaCount == 0, breakdown.cjkHanCount > 0 {
                let detected = LanguageDetector.detectWithConfidence(text, threshold: 0.45).language
                if let detected, detected.hasPrefix("zh") {
                    return 1.0
                }
            }
            return Double(total - targetCount) / Double(total)

        case "ko":
            let targetCount = breakdown.hangulCount
            return Double(total - targetCount) / Double(total)

        case "en", "fr", "de", "es", "it", "pt", "nl", "pl", "sv", "tr", "id", "vi":
            // Non-Latin characters are always foreign to Latin-script target languages.
            let nonLatinCount = total - breakdown.latinCount
            if breakdown.latinCount == 0 {
                return 1.0
            }
            // When Latin characters dominate, consult LanguageDetector to distinguish e.g. French vs English.
            let detection = LanguageDetector.detectWithConfidence(text, threshold: 0.45)
            if let detectedLang = detection.language,
               normalizedLanguageBase(detectedLang) != targetBase,
               Double(breakdown.latinCount) / Double(total) >= 0.5
            {
                return 1.0
            }
            return Double(nonLatinCount) / Double(total)

        default:
            let detection = LanguageDetector.detectWithConfidence(text, threshold: 0.4)
            if let detectedLang = detection.language {
                return normalizedLanguageBase(detectedLang) == targetBase ? 0.0 : 1.0
            }
            return 0.0
        }
    }

    private static func normalizedLanguageBase(_ code: String) -> String {
        let lower = code.lowercased()
        if lower.hasPrefix("zh") { return "zh" }
        if lower.hasPrefix("pt") { return "pt" }
        return lower.components(separatedBy: "-").first ?? lower
    }

    // MARK: - Code / Error Detection

    private static let errorPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\bTraceback\s*\(most recent call last\)"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:Traceback|Fatal error|Segmentation fault|EXC_BAD_ACCESS|SIGSEGV|SIGABRT)\b"#),
        try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9]*(?:Error|Exception)\b\s*[:(]"#),
        try! NSRegularExpression(pattern: #"(?:^|\s)(?:Error|Exception|Panic|WARN|ERROR|FATAL)\s*:\s*\S"#, options: [.anchorsMatchLines]),
        try! NSRegularExpression(pattern: #"File\s+"[^"]+",\s+line\s+\d+"#),
        try! NSRegularExpression(pattern: #"\b[A-Za-z0-9_./-]+\.[A-Za-z]{1,6}:\d+(?::\d+)?\b"#),
        try! NSRegularExpression(pattern: #"\bat\s+line\s+\d+\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"^\s+at\s+\S+\([^)]*:\d+(?::\d+)?\)"#, options: [.anchorsMatchLines]),
    ]

    private static let codeKeywordPattern = try! NSRegularExpression(
        pattern: #"\b(?:func|class|struct|enum|protocol|extension|import|const|let|var|def|return|async|await|public|private|internal|guard|switch|case|try|catch|throw|throws|interface|typedef|namespace|SELECT|FROM|WHERE)\b"#
    )

    private static let yamlLinePattern = try! NSRegularExpression(
        pattern: #"^\s*[A-Za-z0-9_.-]+\s*:\s*(?:\S.*)?$"#,
        options: [.anchorsMatchLines]
    )

    /// Returns `true` when `text` matches high-confidence error, exception, or stack-trace signatures
    /// (as opposed to plain source code / JSON / YAML).
    static func looksLikeErrorOrStackTrace(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        for regex in errorPatterns where regex.firstMatch(in: trimmed, range: nsRange) != nil {
            return true
        }
        return false
    }

    static func detectCodeOrError(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        // 1. High-confidence error / stack trace patterns
        if looksLikeErrorOrStackTrace(trimmed) {
            return true
        }

        // 2. JSON object / array structure
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            if let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil
            {
                return true
            }
            if trimmed.contains("\":") || trimmed.contains("\": ") {
                return true
            }
        }

        // 3. Multi-line YAML structure (>= 3 key: value lines)
        let lines = trimmed.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if lines.count >= 3 {
            let yamlMatches = yamlLinePattern.numberOfMatches(in: trimmed, range: nsRange)
            if yamlMatches >= 3 && Double(yamlMatches) / Double(lines.count) >= 0.6 {
                return true
            }
        }

        // 4. Code keywords + code syntax punctuation
        let keywordMatches = codeKeywordPattern.numberOfMatches(in: trimmed, range: nsRange)
        let codeSymbolScore = countCodeSyntaxIndicators(trimmed)

        if keywordMatches >= 1 && codeSymbolScore >= 2 {
            return true
        }
        if keywordMatches >= 2 && (trimmed.contains("(") || trimmed.contains("{") || trimmed.contains("=") || trimmed.contains(":")) {
            return true
        }
        if codeSymbolScore >= 4 {
            return true
        }

        return false
    }

    private static func countCodeSyntaxIndicators(_ text: String) -> Int {
        var score = 0
        let tokens = ["=>", "->", "::", "!=", "===", "&&", "||", "();", "{}", "[]"]
        for token in tokens where text.contains(token) {
            score += 2
        }
        let braces = text.filter { $0 == "{" || $0 == "}" }.count
        if braces >= 2 { score += 2 }
        let semicolons = text.filter { $0 == ";" }.count
        if semicolons >= 1 && (text.contains("(") || text.contains("=")) { score += 2 }
        if text.contains("()") || (text.contains("(") && text.contains(")") && text.contains(".")) {
            score += 1
        }
        return score
    }

    /// Detects code identifiers (camelCase, snake_case, dotted symbols, CLI flags) in developer apps.
    private static func looksLikeTechnicalIdentifierOrCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return false }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count <= 4 {
            if trimmed.contains("_") || trimmed.contains("::") || trimmed.contains("--") {
                return true
            }
            // camelCase / PascalCase with internal uppercase after lowercase (e.g. viewDidLoad, NSWorkspace.shared)
            let scalars = Array(trimmed.unicodeScalars)
            for i in 1..<scalars.count {
                if CharacterSet.lowercaseLetters.contains(scalars[i - 1])
                    && CharacterSet.uppercaseLetters.contains(scalars[i])
                {
                    return true
                }
            }
            // Dot-chained identifier like `NSWorkspace.shared.frontmostApplication`
            if words.count == 1, trimmed.contains("."), !trimmed.hasSuffix(".") {
                return true
            }
        }
        return false
    }

    private static func countForeignWords(_ text: String) -> Int {
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let parts = text
            .components(separatedBy: separators)
            .filter { part in
                part.unicodeScalars.contains(where: { $0.properties.isAlphabetic })
            }
        return parts.count
    }
}
