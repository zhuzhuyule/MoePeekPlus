import AppKit
import SwiftUI

/// Structured entry rendered by `CompactWordCardView` for 1~2 word lookup queries.
struct CompactWordEntry: Equatable, Sendable {
    let headword: String
    let phonetic: String?
    let partOfSpeech: String?
    let definitions: [String]
    let example: String?
    let rawFallbackText: String
}

/// Pure classifier and resilient parser for the lightweight word card.
/// Never relies on an offline dictionary DB; gracefully degrades unstructured provider output.
enum CompactWordCardModel {
    private static let sentencePunctuation = CharacterSet(charactersIn: "。！？；，,?!;:")
    private static let phoneticRegex = try? NSRegularExpression(
        pattern: #"(?:\/[^\/\n]{1,36}\/|\[[^\[\]\n]{1,36}\])"#,
        options: []
    )
    private static let posRegex = try? NSRegularExpression(
        pattern: #"(?i)^(?:[-*•\d.\s]*)(vt\.|vi\.|adj\.|adv\.|prep\.|conj\.|pron\.|phr\.|int\.|n\.|v\.|noun|verb|adjective|adverb|名词|动词|形容词|副词|短语)\s*(.*)$"#,
        options: []
    )

    /// Returns `true` when `query` is a concise 1~2 word query eligible for `CompactWordCardView`.
    /// Long sentences (3+ words, multi-line text, URLs, or sentence punctuation) smoothly fall back
    /// to standard translation cards.
    static func isEligibleWordQuery(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return false }
        guard !trimmed.contains("\n"), !trimmed.contains("\r") else { return false }
        guard !trimmed.contains("://") else { return false }
        guard trimmed.rangeOfCharacter(from: sentencePunctuation) == nil else { return false }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty, tokens.count <= 2 else { return false }

        // Long single CJK clauses (e.g. a full Chinese sentence without spaces) should use sentence card.
        if tokens.count == 1, isPrimarilyCJK(trimmed) {
            return trimmed.count <= 6
        }

        // Reject strings ending with sentence-terminating period if multi-word.
        if tokens.count == 2, trimmed.hasSuffix(".") {
            return false
        }

        return true
    }

    /// Parse provider response text into a clean `CompactWordEntry`.
    /// Always produces at least one displayable definition when `responseText` is non-empty.
    static func parse(headword: String, responseText: String) -> CompactWordEntry {
        let cleanHeadword = headword.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanResponse = MarkdownSupport.removingAttachmentPlaceholders(responseText)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanResponse.isEmpty else {
            return CompactWordEntry(
                headword: cleanHeadword,
                phonetic: nil,
                partOfSpeech: nil,
                definitions: [],
                example: nil,
                rawFallbackText: ""
            )
        }

        var phonetic: String?
        var partOfSpeech: String?
        var definitions: [String] = []
        var example: String?

        let rawLines = cleanResponse
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in rawLines {
            let stripped = stripMarkdownPrefix(line)
            if stripped.isEmpty { continue }

            // Skip line that merely repeats the headword verbatim.
            if stripped.caseInsensitiveCompare(cleanHeadword) == .orderedSame {
                continue
            }

            // Detect example line.
            if example == nil, let extractedExample = extractExample(from: stripped) {
                example = extractedExample
                continue
            }

            var working = stripped

            // Extract first phonetic token if present.
            if phonetic == nil, let match = extractPhonetic(from: working) {
                phonetic = match.phonetic
                working = match.remainder
            }

            // Extract leading part-of-speech tag if present.
            if let match = extractPartOfSpeech(from: working) {
                if partOfSpeech == nil {
                    partOfSpeech = match.pos
                }
                if !match.remainder.isEmpty {
                    definitions.append(match.remainder)
                }
                continue
            }

            if !working.isEmpty {
                definitions.append(working)
            }
        }

        // If single line contains semicolon-separated definitions, split up to 3 compact items.
        if definitions.count == 1, definitions[0].contains("；") || definitions[0].contains(";") {
            let parts = definitions[0]
                .components(separatedBy: CharacterSet(charactersIn: "；;"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parts.isEmpty {
                definitions = Array(parts.prefix(4))
            }
        } else if definitions.count > 4 {
            definitions = Array(definitions.prefix(4))
        }

        // Graceful degradation: never leave definitions blank when response has text.
        if definitions.isEmpty {
            definitions = [cleanResponse]
        }

        return CompactWordEntry(
            headword: cleanHeadword,
            phonetic: phonetic,
            partOfSpeech: partOfSpeech,
            definitions: definitions,
            example: example,
            rawFallbackText: cleanResponse
        )
    }

    private static func isPrimarilyCJK(_ text: String) -> Bool {
        var cjkCount = 0
        var total = 0
        for scalar in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
            total += 1
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
            {
                cjkCount += 1
            }
        }
        return total > 0 && Double(cjkCount) / Double(total) >= 0.5
    }

    private static func stripMarkdownPrefix(_ line: String) -> String {
        var s = line
        while s.hasPrefix("#") || s.hasPrefix(">") {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ") {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        s = s.replacingOccurrences(of: "**", with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractExample(from line: String) -> String? {
        let prefixes = ["例句：", "例句:", "例：", "例:", "Example:", "example:", "e.g.", "E.g."]
        for prefix in prefixes {
            if line.hasPrefix(prefix) {
                let body = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return body.isEmpty ? nil : body
            }
        }
        return nil
    }

    private static func extractPhonetic(from line: String) -> (phonetic: String, remainder: String)? {
        guard let regex = phoneticRegex else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              let swiftRange = Range(match.range, in: line)
        else { return nil }
        let token = String(line[swiftRange])
        // Avoid matching URL paths or numeric dates like 2026/11/30.
        if token.contains("http") || token.allSatisfy({ $0.isNumber || $0 == "/" || $0 == "-" }) {
            return nil
        }
        var remainder = line
        remainder.removeSubrange(swiftRange)
        remainder = remainder
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (token, remainder)
    }

    private static func extractPartOfSpeech(from line: String) -> (pos: String, remainder: String)? {
        guard let regex = posRegex else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              match.numberOfRanges >= 3,
              let posRange = Range(match.range(at: 1), in: line),
              let remRange = Range(match.range(at: 2), in: line)
        else { return nil }
        let pos = String(line[posRange])
        let remainder = String(line[remRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (pos, remainder)
    }
}

/// Lightweight dictionary-style card for 1~2 word queries inside the Lookup popup.
/// Renders headword, phonetic, POS badge, high-frequency meanings, optional example,
/// and Copy / 深度解释 actions in strict light theme.
struct CompactWordCardView: View {
    let entry: CompactWordEntry
    let providerName: String?
    let onCopy: (String) -> Void
    let onDeepExplain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Headword + phonetic + POS badge
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.headword)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(2)

                if let phonetic = entry.phonetic {
                    Text(phonetic)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .lineLimit(1)
                }

                if let pos = entry.partOfSpeech {
                    Text(pos)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(LightThemeTokens.activePillBackground, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 0.75)
                        )
                }

                Spacer(minLength: 4)

                if let providerName, !providerName.isEmpty {
                    Text(providerName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                }
            }

            // High-frequency meanings
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(entry.definitions.enumerated()), id: \.offset) { index, definition in
                    HStack(alignment: .top, spacing: 6) {
                        if entry.definitions.count > 1 {
                            Text("\(index + 1).")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                        Text(definition)
                            .font(.system(size: 13))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Optional example
            if let example = entry.example, !example.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Rectangle()
                        .fill(LightThemeTokens.activePillBorder)
                        .frame(width: 2)
                        .clipShape(Capsule())
                    Text(example)
                        .font(.system(size: 12))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Divider()

            // Bottom action buttons: Copy + 深度解释
            HStack(spacing: 8) {
                Button {
                    let copyText = entry.definitions.joined(separator: "\n")
                    ClipboardWriteCoordinator.suppressNextChange(matching: copyText)
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(copyText, forType: .string) {
                        onCopy(copyText)
                    }
                } label: {
                    Label(String(localized: "复制"), systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }

                Button {
                    onDeepExplain()
                } label: {
                    Label(String(localized: "深度解释"), systemImage: "sparkles")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .lightCardSurface(cornerRadius: 8)
    }
}
