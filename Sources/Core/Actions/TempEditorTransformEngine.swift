import Foundation

/// Result of a pure string transformation inside the lightweight temporary editor (scratchpad).
struct TempEditorTransformResult: Equatable, Sendable {
    let text: String
    /// Updated UTF-16 selection range compatible with `NSTextView.selectedRange()`.
    let selectedRange: NSRange
    /// Detected language tag when wrapping a fenced code block (nil when removing fence or undetected).
    let detectedLanguage: String?
    /// True when a toggle action stripped existing formatting (numbering, bullet prefix, or code fence).
    let wasRemoved: Bool
}

/// Pure, zero-dependency Swift string transformation engine for the popup lightweight temporary editor.
/// All operations support both full-text mode (`selectedRange.length == 0`) and partial-selection mode
/// (`selectedRange.length > 0`) with deterministic UTF-16 range updates.
enum TempEditorTransformEngine: Sendable {
    static let maxLanguageDetectionUTF8Bytes = 8_192

    private static let numberedPrefixRegex = try! NSRegularExpression(pattern: #"^([ \t]*)\d+\.\s+"#)
    private static let bulletPrefixRegex = try! NSRegularExpression(pattern: #"^([ \t]*)-\s+"#)
    private static let openingFenceRegex = try! NSRegularExpression(pattern: #"^```[A-Za-z0-9_+-]*[ \t]*$"#)
    private static let closingFenceRegex = try! NSRegularExpression(pattern: #"^```[ \t]*$"#)

    // Pre-compiled language detection regexes (compiled once, never per call)
    private static let htmlTagRegex = try! NSRegularExpression(
        pattern: #"</?(?:div|span|p|body|head|section|article|header|footer|nav|main|script|style|a|img|ul|ol|li|h[1-6]|table|tr|td|th|form|input|button|label|textarea)\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let sqlRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:SELECT\b[\s\S]+\bFROM\b|INSERT\s+INTO\b|UPDATE\s+\w+\s+SET\b|DELETE\s+FROM\b|CREATE\s+(?:OR\s+REPLACE\s+)?(?:TABLE|VIEW|INDEX)\b|ALTER\s+TABLE\b|DROP\s+TABLE\b)"#
    )
    private static let swiftFuncRegex = try! NSRegularExpression(
        pattern: #"\bfunc\s+[A-Za-z_]\w*\s*\([^)]*\)\s*(?:async\s*)?(?:throws\s*)?(?:->|\{)"#
    )
    private static let swiftTypeRegex = try! NSRegularExpression(
        pattern: #"\b(?:struct|enum|protocol|extension|actor)\s+[A-Z]\w*"#
    )
    private static let pythonDefRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:async\s+)?def\s+[A-Za-z_]\w*\s*\([^)]*\)\s*(?:->\s*[^:\n]+)?:"#
    )
    private static let pythonFromImportRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*from\s+[A-Za-z_][\w.]*\s+import\s+"#
    )
    private static let pythonClassRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*class\s+[A-Za-z_]\w*(?:\([^)]*\))?:"#
    )
    private static let pythonPrintRegex = try! NSRegularExpression(
        pattern: #"\bprint\s*\("#
    )
    private static let pythonImportRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*import\s+[a-z_]\w*(?:\s+as\s+\w+)?\s*$"#
    )
    private static let tsInterfaceRegex = try! NSRegularExpression(
        pattern: #"\b(?:export\s+)?interface\s+[A-Z]\w*\s*\{"#
    )
    private static let tsTypeAliasRegex = try! NSRegularExpression(
        pattern: #"\b(?:export\s+)?type\s+[A-Z]\w*\s*="#
    )
    private static let tsTypeAnnotationRegex = try! NSRegularExpression(
        pattern: #":\s*(?:string|number|boolean|unknown|never|void|Promise<|Record<|Array<)"#
    )
    private static let jsFunctionRegex = try! NSRegularExpression(
        pattern: #"\b(?:export\s+(?:default\s+)?)?(?:async\s+)?function\s+[A-Za-z_$]\w*\s*\("#
    )
    private static let jsVarDeclRegex = try! NSRegularExpression(
        pattern: #"\b(?:const|let|var)\s+[A-Za-z_$]\w*\s*="#
    )
    private static let jsImportRegex = try! NSRegularExpression(
        pattern: #"(?m)^import\s+.+\s+from\s+['"]"#
    )
    private static let bashCommandRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:export\s+[A-Z_][A-Z0-9_]*=|echo\s+|curl\s+|grep\s+|awk\s+|sed\s+|chmod\s+|mkdir\s+|sudo\s+|cd\s+|git\s+|npm\s+|pnpm\s+|yarn\s+|swift\s+|xcodebuild\s+|brew\s+)"#
    )
    private static let bashIfRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*if\s+\[\[?\s+.+\s+\]\]?"#
    )
    private static let bashFiDoneRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:fi|done)\s*$"#
    )
    private static let cssPropRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:display|color|background(?:-color)?|font-(?:size|weight|family)|padding(?:-(?:top|bottom|left|right))?|margin(?:-(?:top|bottom|left|right))?|border(?:-radius)?|position|width|height|flex(?:-direction)?|justify-content|align-items|grid-template|z-index|opacity)\s*:\s*[^;{}]+;"#
    )
    private static let cssSelectorRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*[.#]?[A-Za-z][\w-]*\s*\{"#
    )

    // MARK: - 1. Numbered List Toggle (`1. 2. 3.`)

    static func toggleNumberedList(
        in text: String,
        selectedRange: NSRange = NSRange(location: 0, length: 0)
    ) -> TempEditorTransformResult {
        let clamped = clampRange(selectedRange, in: text)
        let targetRange = clamped.length > 0 ? lineExpandedRange(for: clamped, in: text) : fullRange(of: text)
        let slice = substring(of: text, nsRange: targetRange)
        let normalizedSlice = normalizeLineEndings(slice)
        let lines = normalizedSlice.components(separatedBy: "\n")
        let nonEmptyIndices = lines.indices.filter {
            !lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmptyIndices.isEmpty else {
            return TempEditorTransformResult(text: text, selectedRange: clamped, detectedLanguage: nil, wasRemoved: false)
        }

        let allNumbered = nonEmptyIndices.allSatisfy { idx in
            let line = lines[idx]
            let r = NSRange(location: 0, length: (line as NSString).length)
            return numberedPrefixRegex.firstMatch(in: line, range: r) != nil
        }

        var updatedLines = lines
        if allNumbered {
            for idx in nonEmptyIndices {
                let line = lines[idx]
                let r = NSRange(location: 0, length: (line as NSString).length)
                updatedLines[idx] = numberedPrefixRegex.stringByReplacingMatches(in: line, range: r, withTemplate: "$1")
            }
        } else {
            var counter = 1
            for idx in nonEmptyIndices {
                let line = lines[idx]
                let r = NSRange(location: 0, length: (line as NSString).length)
                let stripped = numberedPrefixRegex.stringByReplacingMatches(in: line, range: r, withTemplate: "$1")
                let leadingIndent = String(stripped.prefix(while: { $0 == " " || $0 == "\t" }))
                let body = String(stripped.dropFirst(leadingIndent.count))
                updatedLines[idx] = "\(leadingIndent)\(counter). \(body)"
                counter += 1
            }
        }

        let replacement = updatedLines.joined(separator: "\n")
        return applyReplacement(
            replacement,
            replacing: targetRange,
            in: text,
            hadSelection: clamped.length > 0,
            detectedLanguage: nil,
            wasRemoved: allNumbered
        )
    }

    // MARK: - 2. Bullet List Toggle (`- `)

    static func toggleBulletList(
        in text: String,
        selectedRange: NSRange = NSRange(location: 0, length: 0)
    ) -> TempEditorTransformResult {
        let clamped = clampRange(selectedRange, in: text)
        let targetRange = clamped.length > 0 ? lineExpandedRange(for: clamped, in: text) : fullRange(of: text)
        let slice = substring(of: text, nsRange: targetRange)
        let normalizedSlice = normalizeLineEndings(slice)
        let lines = normalizedSlice.components(separatedBy: "\n")
        let nonEmptyIndices = lines.indices.filter {
            !lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmptyIndices.isEmpty else {
            return TempEditorTransformResult(text: text, selectedRange: clamped, detectedLanguage: nil, wasRemoved: false)
        }

        let allBulleted = nonEmptyIndices.allSatisfy { idx in
            let line = lines[idx]
            let r = NSRange(location: 0, length: (line as NSString).length)
            return bulletPrefixRegex.firstMatch(in: line, range: r) != nil
        }

        var updatedLines = lines
        if allBulleted {
            for idx in nonEmptyIndices {
                let line = lines[idx]
                let r = NSRange(location: 0, length: (line as NSString).length)
                updatedLines[idx] = bulletPrefixRegex.stringByReplacingMatches(in: line, range: r, withTemplate: "$1")
            }
        } else {
            for idx in nonEmptyIndices {
                let line = lines[idx]
                let r = NSRange(location: 0, length: (line as NSString).length)
                if bulletPrefixRegex.firstMatch(in: line, range: r) != nil {
                    continue
                }
                let leadingIndent = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
                let body = String(line.dropFirst(leadingIndent.count))
                updatedLines[idx] = "\(leadingIndent)- \(body)"
            }
        }

        let replacement = updatedLines.joined(separator: "\n")
        return applyReplacement(
            replacement,
            replacing: targetRange,
            in: text,
            hadSelection: clamped.length > 0,
            detectedLanguage: nil,
            wasRemoved: allBulleted
        )
    }

    // MARK: - 3. Fenced Code Block Toggle (`</>` with Local Language Detection)

    static func toggleCodeBlock(
        in text: String,
        selectedRange: NSRange = NSRange(location: 0, length: 0)
    ) -> TempEditorTransformResult {
        let clamped = clampRange(selectedRange, in: text)
        let hadSelection = clamped.length > 0
        let targetRange = hadSelection ? clamped : fullRange(of: text)
        let slice = substring(of: text, nsRange: targetRange)
        guard !slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return TempEditorTransformResult(text: text, selectedRange: clamped, detectedLanguage: nil, wasRemoved: false)
        }

        let normalizedSlice = normalizeLineEndings(slice)
        let edgeSplit = splitOuterNewlines(normalizedSlice)
        let leadingNewlines = hadSelection ? edgeSplit.leading : ""
        let trailingNewlines = hadSelection ? edgeSplit.trailing : ""
        let lines = edgeSplit.core.components(separatedBy: "\n")

        if lines.count >= 2,
           let first = lines.first,
           let last = lines.last,
           matches(openingFenceRegex, in: first.trimmingCharacters(in: .whitespaces)),
           matches(closingFenceRegex, in: last.trimmingCharacters(in: .whitespaces))
        {
            let inner = lines.dropFirst().dropLast().joined(separator: "\n")
            let unwrapped = "\(leadingNewlines)\(inner)\(trailingNewlines)"
            return applyReplacement(
                unwrapped,
                replacing: targetRange,
                in: text,
                hadSelection: hadSelection,
                detectedLanguage: nil,
                wasRemoved: true
            )
        }

        let inner: String
        if hadSelection {
            inner = edgeSplit.core
        } else {
            var s = normalizedSlice
            while s.hasSuffix("\n") {
                s.removeLast()
            }
            inner = s
        }
        let detected = detectCodeLanguage(in: inner)
        let fenceHeader = detected.map { "```\($0)" } ?? "```"
        let wrapped = "\(leadingNewlines)\(fenceHeader)\n\(inner)\n```\(trailingNewlines)"

        return applyReplacement(
            wrapped,
            replacing: targetRange,
            in: text,
            hadSelection: hadSelection,
            detectedLanguage: detected,
            wasRemoved: false
        )
    }

    /// Lightweight offline language detector for fenced code block tagging.
    /// Recognizes `json`, `html`, `sql`, `swift`, `python`, `typescript`, `javascript`, `bash`, and `css`;
    /// returns `nil` for plain prose or ambiguous snippets.
    /// Scans at most `maxLanguageDetectionUTF8Bytes` (8 KB, truncated on character boundary) to prevent
    /// regex backtracking spikes on very large inputs.
    static func detectCodeLanguage(in code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let sample = truncateUTF8Prefix(trimmed, maxBytes: maxLanguageDetectionUTF8Bytes)

        // 1. JSON: exact structural validation (bounded to 8 KB prefix cap; zero false positives)
        if trimmed.utf8.count <= maxLanguageDetectionUTF8Bytes,
           ((sample.hasPrefix("{") && sample.hasSuffix("}"))
            || (sample.hasPrefix("[") && sample.hasSuffix("]"))),
           let data = sample.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil
        {
            return "json"
        }

        let lower = sample.lowercased()

        // 2. HTML
        if lower.contains("<!doctype html") || lower.contains("<html") {
            return "html"
        }
        let htmlTagCount = countMatches(htmlTagRegex, in: sample)
        if htmlTagCount >= 2 {
            return "html"
        }

        // 3. SQL
        if matches(sqlRegex, in: sample) {
            return "sql"
        }

        // 4. Bash / Shell (shebang or strong shell syntax)
        if sample.hasPrefix("#!/bin/bash")
            || sample.hasPrefix("#!/bin/sh")
            || sample.hasPrefix("#!/usr/bin/env bash")
            || sample.hasPrefix("#!/usr/bin/env zsh")
        {
            return "bash"
        }

        // 5. Scored heuristics across Swift / Python / TypeScript / JavaScript / Bash / CSS
        var scores: [String: Int] = [:]

        // Swift
        var swiftScore = 0
        let swiftStrong = [
            "@MainActor", "@Observable", "@State", "@Binding", "@Published", "@Environment",
            "import SwiftUI", "import Foundation", "import AppKit", "import UIKit",
            "guard let ", "if let ", "nonisolated", "Sendable", "some View",
        ]
        for token in swiftStrong where sample.contains(token) {
            swiftScore += 3
        }
        if matches(swiftFuncRegex, in: sample) {
            swiftScore += 3
        }
        if matches(swiftTypeRegex, in: sample) {
            swiftScore += 2
        }
        if sample.contains("let ") && sample.contains(": ") && sample.contains(" = ") {
            swiftScore += 1
        }
        if swiftScore > 0 { scores["swift"] = swiftScore }

        // Python
        var pythonScore = 0
        if matches(pythonDefRegex, in: sample) {
            pythonScore += 4
        }
        if matches(pythonFromImportRegex, in: sample) {
            pythonScore += 3
        }
        if matches(pythonClassRegex, in: sample) {
            pythonScore += 3
        }
        if sample.contains("elif ") || sample.contains("if __name__ ==") || sample.contains("@dataclass") {
            pythonScore += 3
        }
        if matches(pythonPrintRegex, in: sample) && !sample.contains(";") {
            pythonScore += 1
        }
        if matches(pythonImportRegex, in: sample) {
            pythonScore += 2
        }
        if pythonScore > 0 { scores["python"] = pythonScore }

        // TypeScript
        var tsScore = 0
        if matches(tsInterfaceRegex, in: sample) {
            tsScore += 4
        }
        if matches(tsTypeAliasRegex, in: sample) {
            tsScore += 4
        }
        if matches(tsTypeAnnotationRegex, in: sample) {
            tsScore += 3
        }
        if sample.contains("as const") || sample.contains("readonly ") || sample.contains("implements ") {
            tsScore += 2
        }
        if tsScore > 0 { scores["typescript"] = tsScore }

        // JavaScript
        var jsScore = 0
        if sample.contains("console.log(") || sample.contains("module.exports") || sample.contains("document.querySelector") {
            jsScore += 3
        }
        if matches(jsFunctionRegex, in: sample) {
            jsScore += 3
        }
        if matches(jsVarDeclRegex, in: sample) {
            jsScore += 2
        }
        if sample.contains("=>") || sample.contains("===") || sample.contains("!==") {
            jsScore += 2
        }
        if matches(jsImportRegex, in: sample) {
            jsScore += 2
        }
        if jsScore > 0 { scores["javascript"] = jsScore }

        // Bash
        var bashScore = 0
        if matches(bashCommandRegex, in: sample) {
            bashScore += 3
        }
        if matches(bashIfRegex, in: sample) || matches(bashFiDoneRegex, in: sample) {
            bashScore += 3
        }
        if sample.contains(" | ") && (sample.contains("grep") || sample.contains("awk") || sample.contains("sed") || sample.contains("xargs") || sample.contains("jq")) {
            bashScore += 2
        }
        if bashScore > 0 { scores["bash"] = bashScore }

        // CSS
        var cssScore = 0
        if sample.contains("{") && sample.contains("}") {
            let cssProps = countMatches(cssPropRegex, in: sample)
            if cssProps >= 2 {
                cssScore += 4
            } else if cssProps == 1 && (sample.contains("@media") || sample.contains(":root") || matches(cssSelectorRegex, in: sample)) {
                cssScore += 3
            }
        }
        if cssScore > 0 { scores["css"] = cssScore }

        // TypeScript is a superset of JS: when both score and TS has explicit type markers, favor TS.
        if let ts = scores["typescript"], ts >= 3, let js = scores["javascript"] {
            scores["typescript"] = ts + min(js, 2)
        }

        let priorityOrder = ["swift", "python", "typescript", "javascript", "bash", "css"]
        var bestLang: String?
        var bestScore = 0
        for lang in priorityOrder {
            if let s = scores[lang], s >= 3, s > bestScore {
                bestScore = s
                bestLang = lang
            }
        }
        return bestLang
    }

    // MARK: - 4. Cleanup Whitespace (`整理`)

    /// Removes redundant blank lines (collapses 2+ consecutive blank lines to 1), strips trailing whitespace
    /// per line, normalizes CRLF/CR to LF, trims outer redundant whitespace, and dedents uniform outer indentation.
    static func cleanupWhitespace(
        in text: String,
        selectedRange: NSRange = NSRange(location: 0, length: 0)
    ) -> TempEditorTransformResult {
        let clamped = clampRange(selectedRange, in: text)
        let targetRange = clamped.length > 0 ? clamped : fullRange(of: text)
        let slice = substring(of: text, nsRange: targetRange)
        guard !slice.isEmpty else {
            return TempEditorTransformResult(text: text, selectedRange: clamped, detectedLanguage: nil, wasRemoved: false)
        }

        let normalized = slice
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 1. Strip trailing spaces/tabs per line
        var lines = normalized.components(separatedBy: "\n").map { line -> String in
            var s = line
            while let last = s.last, last == " " || last == "\t" {
                s.removeLast()
            }
            return s
        }

        // 2. Drop leading and trailing empty lines
        while let first = lines.first, first.isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }

        guard !lines.isEmpty else {
            return applyReplacement(
                "",
                replacing: targetRange,
                in: text,
                hadSelection: clamped.length > 0,
                detectedLanguage: nil,
                wasRemoved: false
            )
        }

        // 3. Dedent common leading spaces/tabs across all non-empty lines (preserves relative code indent)
        let nonEmptyLines = lines.filter { !$0.isEmpty }
        let minIndent = nonEmptyLines.map { line in
            line.prefix(while: { $0 == " " || $0 == "\t" }).count
        }.min() ?? 0
        if minIndent > 0 {
            lines = lines.map { line in
                line.isEmpty ? "" : String(line.dropFirst(min(minIndent, line.count)))
            }
        }

        // 4. Collapse consecutive blank lines (max 1 blank line between paragraphs)
        var collapsed: [String] = []
        var previousWasEmpty = false
        for line in lines {
            if line.isEmpty {
                if !previousWasEmpty {
                    collapsed.append("")
                }
                previousWasEmpty = true
            } else {
                collapsed.append(line)
                previousWasEmpty = false
            }
        }

        let cleaned = collapsed.joined(separator: "\n")
        return applyReplacement(
            cleaned,
            replacing: targetRange,
            in: text,
            hadSelection: clamped.length > 0,
            detectedLanguage: nil,
            wasRemoved: false
        )
    }

    // MARK: - Private UTF-16 Range Helpers

    private static func fullRange(of text: String) -> NSRange {
        NSRange(location: 0, length: (text as NSString).length)
    }

    private static func clampRange(_ range: NSRange, in text: String) -> NSRange {
        let totalLen = (text as NSString).length
        let loc = max(0, min(range.location, totalLen))
        let len = max(0, min(range.length, totalLen - loc))
        return NSRange(location: loc, length: len)
    }

    /// Expands a non-empty UTF-16 range to cover complete lines (excluding trailing newline outside selection).
    private static func lineExpandedRange(for range: NSRange, in text: String) -> NSRange {
        let nsText = text as NSString
        var effectiveRange = range
        // If selection ends immediately after a newline (e.g. triple-click), avoid pulling in the following line.
        if effectiveRange.length > 2,
           nsText.substring(with: NSRange(location: effectiveRange.location + effectiveRange.length - 2, length: 2)) == "\r\n"
        {
            effectiveRange.length -= 2
        } else if effectiveRange.length > 1 {
            let lastChar = nsText.substring(with: NSRange(location: effectiveRange.location + effectiveRange.length - 1, length: 1))
            if lastChar == "\n" || lastChar == "\r" {
                effectiveRange.length -= 1
            }
        }
        var lineRange = nsText.lineRange(for: effectiveRange)
        if lineRange.length > 0,
           nsText.substring(with: NSRange(location: lineRange.location + lineRange.length - 1, length: 1)) == "\n"
        {
            lineRange.length -= 1
        }
        if lineRange.length > 0,
           nsText.substring(with: NSRange(location: lineRange.location + lineRange.length - 1, length: 1)) == "\r"
        {
            lineRange.length -= 1
        }
        return lineRange
    }

    private static func normalizeLineEndings(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func splitOuterNewlines(_ s: String) -> (leading: String, core: String, trailing: String) {
        var leading = ""
        var start = s.startIndex
        while start < s.endIndex, s[start] == "\n" {
            leading.append("\n")
            start = s.index(after: start)
        }

        var trailing = ""
        var end = s.endIndex
        while end > start {
            let prev = s.index(before: end)
            if s[prev] == "\n" {
                trailing.append("\n")
                end = prev
            } else {
                break
            }
        }

        return (leading, String(s[start..<end]), trailing)
    }

    /// Safely truncates `text` to at most `maxBytes` UTF-8 bytes without splitting any extended grapheme cluster.
    static func truncateUTF8Prefix(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        var byteCount = 0
        var endIndex = text.startIndex
        for index in text.indices {
            let charBytes = text[index].utf8.count
            if byteCount + charBytes > maxBytes {
                break
            }
            byteCount += charBytes
            endIndex = text.index(after: index)
        }
        return String(text[..<endIndex])
    }

    private static func substring(of text: String, nsRange: NSRange) -> String {
        (text as NSString).substring(with: nsRange)
    }

    private static func applyReplacement(
        _ replacement: String,
        replacing targetRange: NSRange,
        in original: String,
        hadSelection: Bool,
        detectedLanguage: String?,
        wasRemoved: Bool
    ) -> TempEditorTransformResult {
        let nsOriginal = original as NSString
        let updated = nsOriginal.replacingCharacters(in: targetRange, with: replacement)
        let repLen = (replacement as NSString).length
        let nextRange = hadSelection
            ? NSRange(location: targetRange.location, length: repLen)
            : NSRange(location: (updated as NSString).length, length: 0)
        return TempEditorTransformResult(
            text: updated,
            selectedRange: nextRange,
            detectedLanguage: detectedLanguage,
            wasRemoved: wasRemoved
        )
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let r = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: r) != nil
    }

    private static func countMatches(_ regex: NSRegularExpression, in text: String) -> Int {
        let r = NSRange(location: 0, length: (text as NSString).length)
        return regex.numberOfMatches(in: text, range: r)
    }
}
