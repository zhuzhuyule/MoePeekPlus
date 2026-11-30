import Foundation

/// Deterministic smart line-break cleaner for OCR & PDF copied text (`⌘⇧N` / `去换行复制`).
/// Rules (PRD P1-4):
/// 1. Preserve empty-line paragraph breaks (`\n\n` or more -> `\n\n`).
/// 2. Preserve structural line starts: `- `, `• `, `* `, `1. ` (ordered lists), `#` (headings), `|` (tables).
/// 3. Join wrapped lines within a paragraph:
///    - English hyphenation (`word-\nnext`) removes the trailing `-` and joins seamlessly (`wordnext`).
///    - CJK boundary (both sides CJK/full-width punctuation) joins seamlessly without inserting a space.
///    - Latin/digit/ASCII boundary inserts a single space.
enum TextLineBreakCleaner {
    static func clean(_ input: String) -> String {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard normalized.contains("\n") else { return normalized }

        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var paragraphs: [String] = []
        var currentBlock: [String] = []

        func flushBlock() {
            guard !currentBlock.isEmpty else { return }
            paragraphs.append(joinLines(currentBlock))
            currentBlock.removeAll(keepingCapacity: true)
        }

        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushBlock()
            } else {
                currentBlock.append(trimmed)
            }
        }
        flushBlock()

        return paragraphs.joined(separator: "\n\n")
    }

    private static func joinLines(_ lines: [String]) -> String {
        guard let first = lines.first else { return "" }
        var result = first

        for line in lines.dropFirst() {
            if isStructuralLineStart(line) || isTableLine(result) {
                result += "\n" + line
                continue
            }

            if shouldDehyphenate(previous: result, next: line) {
                result.removeLast()
                result += line
                continue
            }

            if shouldJoinWithoutSpace(previous: result, next: line) {
                result += line
            } else {
                result += " " + line
            }
        }

        return result
    }

    private static func isStructuralLineStart(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ") {
            return true
        }
        if line.hasPrefix("#") || line.hasPrefix("|") {
            return true
        }
        // Ordered list prefix like "1. ", "12. ", "1) "
        var index = line.startIndex
        var digitCount = 0
        while index < line.endIndex, line[index].isASCII, line[index].isNumber {
            digitCount += 1
            index = line.index(after: index)
        }
        if digitCount > 0, index < line.endIndex {
            let punct = line[index]
            let nextIndex = line.index(after: index)
            if (punct == "." || punct == ")"), nextIndex < line.endIndex, line[nextIndex] == " " {
                return true
            }
        }
        return false
    }

    private static func isTableLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") || trimmed.hasSuffix("|")
    }

    private static func shouldDehyphenate(previous: String, next: String) -> Bool {
        guard previous.count >= 2,
              previous.last == "-",
              let charBeforeHyphen = previous.dropLast().last,
              let firstNext = next.first
        else { return false }

        return isASCIILetter(charBeforeHyphen) && isASCIILetter(firstNext)
    }

    private static func shouldJoinWithoutSpace(previous: String, next: String) -> Bool {
        guard let lastChar = previous.last, let firstChar = next.first else { return true }
        return isCJKOrFullWidth(lastChar) && isCJKOrFullWidth(firstChar)
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        guard character.isASCII, let scalar = character.unicodeScalars.first else { return false }
        return (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }

    private static func isCJKOrFullWidth(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)      // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)      // CJK Extension A
            || (0x3000...0x303F).contains(v)      // CJK Symbols and Punctuation
            || (0x3040...0x30FF).contains(v)      // Hiragana & Katakana
            || (0xAC00...0xD7AF).contains(v)      // Hangul Syllables
            || (0xFF00...0xFFEF).contains(v)      // Halfwidth & Fullwidth Forms
    }
}
