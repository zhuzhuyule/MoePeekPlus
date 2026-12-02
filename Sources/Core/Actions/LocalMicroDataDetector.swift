import Defaults
import Foundation

/// Compact zero-latency local micro-data items detected directly from source text without LLM calls.
enum LocalMicroDataItem: Identifiable, Equatable, Sendable {
    case unixTimestamp(raw: String, formattedBeijingTime: String, isMilliseconds: Bool)
    case hexColor(raw: String, normalizedHex: String, red: Int, green: Int, blue: Int)
    case url(raw: String, normalizedURL: String)
    case filePath(raw: String, expandedPath: String)

    var id: String {
        switch self {
        case let .unixTimestamp(raw, _, _): "ts:\(raw)"
        case let .hexColor(_, hex, _, _, _): "hex:\(hex)"
        case let .url(_, normalized): "url:\(normalized)"
        case let .filePath(raw, _): "path:\(raw)"
        }
    }

    var badgeLabel: String {
        switch self {
        case let .unixTimestamp(_, _, isMs): isMs ? "时间戳(ms)" : "时间戳(s)"
        case .hexColor: "颜色"
        case .url: "链接"
        case .filePath: "路径"
        }
    }

    var displayValue: String {
        switch self {
        case let .unixTimestamp(_, formatted, _): formatted
        case let .hexColor(_, hex, r, g, b): "\(hex) · rgb(\(r), \(g), \(b))"
        case let .url(_, normalized): normalized
        case let .filePath(raw, _): raw
        }
    }

    var copyValue: String {
        switch self {
        case let .unixTimestamp(_, formatted, _): formatted
        case let .hexColor(_, hex, r, g, b): "\(hex) rgb(\(r), \(g), \(b))"
        case let .url(_, normalized): normalized
        case let .filePath(_, expanded): expanded
        }
    }

    var iconSystemName: String {
        switch self {
        case .unixTimestamp: "clock"
        case .hexColor: "paintpalette"
        case .url: "link"
        case .filePath: "folder"
        }
    }
}

/// Pure regex/parser detector for Unix timestamps, HEX colors, URLs, and local file paths (< 1ms).
enum LocalMicroDataDetector {
    private static let timestampRegex = try! NSRegularExpression(pattern: #"(?<![0-9A-Za-z])(\d{13}|\d{10})(?![0-9A-Za-z])"#)
    private static let hexColorRegex = try! NSRegularExpression(pattern: #"(?<![0-9A-Za-z])#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})(?![0-9A-Za-z])"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>\"'\)\]\u3000-\u303F\uFF00-\uFFEF]+"#, options: [.caseInsensitive])
    private static let filePathRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z:])((?:~/|/(?:Users|Applications|Library|System|Volumes|opt|etc|var|tmp|usr|private|home)/)[^\s<>\"'\)\]]+)"#
    )

    static func detect(in text: String, maxItems: Int = 4) -> [LocalMicroDataItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxItems > 0 else { return [] }

        var results: [LocalMicroDataItem] = []
        var seen = Set<String>()
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        func appendUnique(_ item: LocalMicroDataItem) {
            guard results.count < maxItems, !seen.contains(item.id) else { return }
            seen.insert(item.id)
            results.append(item)
        }

        // 1. Unix Timestamps (10-digit seconds or 13-digit milliseconds, 2001..2049)
        for match in timestampRegex.matches(in: trimmed, range: fullRange) {
            guard results.count < maxItems,
                  let range = Range(match.range(at: 1), in: trimmed)
            else { continue }
            let raw = String(trimmed[range])
            if let item = parseUnixTimestamp(raw) {
                appendUnique(item)
            }
        }

        // 2. HEX Colors (#RRGGBB or #RGB)
        for match in hexColorRegex.matches(in: trimmed, range: fullRange) {
            guard results.count < maxItems,
                  let wholeRange = Range(match.range(at: 0), in: trimmed),
                  let digitsRange = Range(match.range(at: 1), in: trimmed)
            else { continue }
            let raw = String(trimmed[wholeRange])
            let digits = String(trimmed[digitsRange])
            if let item = parseHexColor(raw: raw, digits: digits) {
                appendUnique(item)
            }
        }

        // 3. URLs (http:// or https://)
        for match in urlRegex.matches(in: trimmed, range: fullRange) {
            guard results.count < maxItems,
                  let range = Range(match.range(at: 0), in: trimmed)
            else { continue }
            var candidate = String(trimmed[range])
            while let last = candidate.last, ".,;:!?".contains(last) {
                candidate.removeLast()
            }
            if let url = URL(string: candidate), url.host != nil {
                appendUnique(.url(raw: candidate, normalizedURL: url.absoluteString))
            }
        }

        // 4. Local File Paths (/... or ~/...)
        let matchedURLRanges = urlRegex.matches(in: trimmed, range: fullRange).map(\.range)
        for match in filePathRegex.matches(in: trimmed, range: fullRange) {
            guard results.count < maxItems else { break }
            let matchRange = match.range(at: 1)
            // Skip paths that are actually part of an already-matched URL
            if matchedURLRanges.contains(where: { NSIntersectionRange($0, matchRange).length > 0 }) {
                continue
            }
            guard let range = Range(matchRange, in: trimmed) else { continue }
            var rawPath = String(trimmed[range])
            while let last = rawPath.last, ".,;:!?".contains(last) {
                rawPath.removeLast()
            }
            guard rawPath.count >= 3 else { continue }
            let expanded = (rawPath as NSString).expandingTildeInPath
            appendUnique(.filePath(raw: rawPath, expandedPath: expanded))
        }

        // Also support standalone generic absolute POSIX paths like `/data/logs/app.log`
        if results.count < maxItems,
           !trimmed.contains("\n"),
           !trimmed.contains(" "),
           trimmed.hasPrefix("/"),
           trimmed.count >= 4,
           trimmed.filter({ $0 == "/" }).count >= 2,
           !trimmed.hasPrefix("//")
        {
            appendUnique(.filePath(raw: trimmed, expandedPath: trimmed))
        }

        return results
    }

    static func formatBeijingTime(unixSeconds: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(formatter.string(from: Date(timeIntervalSince1970: unixSeconds))) CST"
    }

    private static func parseUnixTimestamp(_ raw: String) -> LocalMicroDataItem? {
        guard let numeric = Int64(raw) else { return nil }
        if raw.count == 10 {
            guard (1_000_000_000...2_524_608_000).contains(numeric) else { return nil }
            let formatted = formatBeijingTime(unixSeconds: TimeInterval(numeric))
            return .unixTimestamp(raw: raw, formattedBeijingTime: formatted, isMilliseconds: false)
        }
        if raw.count == 13 {
            guard (1_000_000_000_000...2_524_608_000_000).contains(numeric) else { return nil }
            let formatted = formatBeijingTime(unixSeconds: TimeInterval(numeric) / 1000.0)
            return .unixTimestamp(raw: raw, formattedBeijingTime: formatted, isMilliseconds: true)
        }
        return nil
    }

    private static func parseHexColor(raw: String, digits: String) -> LocalMicroDataItem? {
        let expanded: String
        if digits.count == 3 {
            expanded = digits.map { "\($0)\($0)" }.joined().uppercased()
        } else if digits.count == 6 {
            expanded = digits.uppercased()
        } else {
            return nil
        }

        guard let value = UInt32(expanded, radix: 16) else { return nil }
        let r = Int((value >> 16) & 0xFF)
        let g = Int((value >> 8) & 0xFF)
        let b = Int(value & 0xFF)
        return .hexColor(raw: raw, normalizedHex: "#\(expanded)", red: r, green: g, blue: b)
    }

    // MARK: - Enhanced URL, Codec, Math, JSON, Base64 & Text Helpers

    /// Unambiguous web TLDs safe to match as bare 2-label domains (e.g. `github.com`, `openai.org`).
    private static let unambiguousBareTLDs: Set<String> = [
        "com", "org", "net", "io", "dev", "me", "co", "cn", "uk", "jp",
        "de", "fr", "kr", "tw", "hk", "sg", "au", "ca", "edu", "gov",
        "xyz", "top", "site", "tech", "cloud", "info", "gg", "tv", "fm",
    ]

    /// TLDs that commonly collide with filenames (`.app`, `.sh`, `.so`, `.ai`, `.cc`, `.run`, `.pro`, `.im`, `.page`).
    /// Only recognized as bare URLs when accompanied by a `/` path, `www.` prefix, or ≥3 domain labels (e.g. `gw.ause.cc`).
    private static let pathOrSubdomainRequiredTLDs: Set<String> = [
        "app", "sh", "so", "ai", "cc", "run", "pro", "im", "page",
    ]

    private static let trackingQueryParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "twclid", "ttclid",
        "mc_cid", "mc_eid", "spm", "spm_id_from", "vd_source", "share_source",
        "share_medium", "share_session_id", "share_from", "share_plat", "share_tag",
        "igshid", "igsh", "si", "ref_src", "ref_url", "feature", "from_spmid",
        "buvid", "is_story_h5", "unique_k", "share_copy_link",
    ]

    /// Resolves a safe Finder reveal target URL. Never returns a URL intended for `NSWorkspace.open`;
    /// callers should only pass this to `NSWorkspace.shared.activateFileViewerSelecting([url])`.
    static func safeFinderRevealURL(for expandedPath: String) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: expandedPath) {
            return URL(fileURLWithPath: expandedPath)
        }
        let parent = URL(fileURLWithPath: expandedPath).deletingLastPathComponent()
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue {
            return parent
        }
        return nil
    }

    /// Resolves an existing, genuine directory (never a file, script, or bundle package) for opening in Terminal.
    static func safeTerminalDirectoryURL(for expandedPath: String, isPackageCheck: (String) -> Bool) -> URL? {
        let fm = FileManager.default
        let candidate = URL(fileURLWithPath: expandedPath)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: expandedPath, isDirectory: &isDir) {
            if isDir.boolValue && !isPackageCheck(expandedPath) {
                return candidate
            }
            let parent = candidate.deletingLastPathComponent()
            var parentIsDir: ObjCBool = false
            if fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
               parentIsDir.boolValue,
               !isPackageCheck(parent.path)
            {
                return parent
            }
            return nil
        }
        let parent = candidate.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        if fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
           parentIsDir.boolValue,
           !isPackageCheck(parent.path)
        {
            return parent
        }
        return nil
    }

    private static let bareDomainRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z@/_.-])((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,12}(?::\d{2,5})?(?:/[^\s<>\"'\)\]\u3000-\u303F\uFF00-\uFFEF]*)?)"#,
        options: [.caseInsensitive]
    )

    /// Detects all safe `http`/`https` URLs in `text`, including:
    /// - Full `http://` / `https://` URLs (including line-broken URLs copied from terminals/PDFs)
    /// - Bare domain URLs such as `github.com/org/repo` or `docs.apple.com` (normalized to `https://...`)
    /// Strictly filters out non-HTTP(S) schemes, emails, and version numbers.
    static func detectAllURLs(in text: String, maxCount: Int = 8) -> [URL] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxCount > 0 else { return [] }

        var urls: [URL] = []
        var seen = Set<String>()

        func addCandidate(_ raw: String, prependHTTPSIfNeeded: Bool) {
            guard urls.count < maxCount else { return }
            var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = candidate.last, ".,;:!?。，；：！？》）】」".contains(last) {
                candidate.removeLast()
            }
            guard !candidate.isEmpty else { return }

            let fullString: String
            if candidate.lowercased().hasPrefix("http://") || candidate.lowercased().hasPrefix("https://") {
                fullString = candidate
            } else if prependHTTPSIfNeeded {
                fullString = "https://\(candidate)"
            } else {
                return
            }

            let resolvedURL: URL?
            if let direct = URL(string: fullString), isSafeWebURL(direct) {
                resolvedURL = direct
            } else if let encoded = encodeURLText(fullString), let parsed = URL(string: encoded), isSafeWebURL(parsed) {
                resolvedURL = parsed
            } else {
                resolvedURL = nil
            }

            guard let url = resolvedURL else { return }
            let key = url.absoluteString.lowercased()
            if seen.insert(key).inserted {
                urls.append(url)
            }
        }

        // 1. If the whole selection is a single URL wrapped across lines (e.g., terminal/PDF wrap),
        //    stitch it cleanly and return immediately so line 1 is NOT duplicated as a truncated URL.
        //    Never stitch if any subsequent line starts with http:// or https:// (multi-URL list).
        if trimmed.contains("\n") {
            let lines = trimmed.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            let subsequentStartsNewURL = lines.dropFirst().contains { line in
                let lower = line.lowercased()
                return lower.hasPrefix("http://") || lower.hasPrefix("https://")
            }
            if lines.count >= 2 && lines.count <= 4,
               let first = lines.first?.lowercased(),
               (first.hasPrefix("http://") || first.hasPrefix("https://")),
               !subsequentStartsNewURL,
               !lines.contains(where: { $0.contains(" ") || $0.isEmpty })
            {
                addCandidate(lines.joined(), prependHTTPSIfNeeded: false)
                if !urls.isEmpty {
                    return urls
                }
            }
        }

        // 2. Explicit http:// or https:// URLs
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let explicitMatches = urlRegex.matches(in: trimmed, range: fullRange)
        for match in explicitMatches {
            if let range = Range(match.range(at: 0), in: trimmed) {
                addCandidate(String(trimmed[range]), prependHTTPSIfNeeded: false)
            }
        }

        // 3. Bare domains (only if not overlapping explicit URLs and TLD is recognized without colliding with filenames)
        if urls.count < maxCount {
            let explicitRanges = explicitMatches.map(\.range)
            for match in bareDomainRegex.matches(in: trimmed, range: fullRange) {
                let matchRange = match.range(at: 1)
                if explicitRanges.contains(where: { NSIntersectionRange($0, matchRange).length > 0 }) {
                    continue
                }
                guard let range = Range(matchRange, in: trimmed) else { continue }
                let raw = String(trimmed[range])
                let hasPath = raw.contains("/")
                let hostPart = raw.split(separator: "/", maxSplits: 1).first.map(String.init) ?? raw
                let hostNoPort = hostPart.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostPart
                let labels = hostNoPort.split(separator: ".")
                guard labels.count >= 2, let tld = labels.last?.lowercased() else { continue }
                let isAllowedTLD = unambiguousBareTLDs.contains(tld)
                    || (pathOrSubdomainRequiredTLDs.contains(tld) && (hasPath || labels.count >= 3))
                guard isAllowedTLD else { continue }
                addCandidate(raw, prependHTTPSIfNeeded: true)
            }
        }

        return urls
    }

    static func isSafeWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              url.user == nil,
              url.password == nil
        else { return false }
        return true
    }

    /// Strips common analytics & tracking query parameters (`utm_*`, `fbclid`, `spm`, `si`, etc.).
    /// Returns `nil` if the URL has no removable tracking parameters.
    static func cleanTrackingURL(_ url: URL) -> (cleaned: String, removedCount: Int)? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              !items.isEmpty
        else { return nil }

        let filtered = items.filter { item in
            let lower = item.name.lowercased()
            if lower.hasPrefix("utm_") { return false }
            return !trackingQueryParams.contains(lower)
        }
        let removedCount = items.count - filtered.count
        guard removedCount > 0 else { return nil }

        components.queryItems = filtered.isEmpty ? nil : filtered
        guard let cleaned = components.url?.absoluteString else { return nil }
        return (cleaned, removedCount)
    }

    /// Decodes percent-encoded UTF-8 sequences (e.g. Chinese URLs `%E4%B8%AD%E6%96%87` -> `中文`)
    /// while preserving control chars / whitespace safety. Returns `nil` if unchanged.
    static func decodeChineseURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("%"),
              let decoded = trimmed.removingPercentEncoding,
              decoded != trimmed,
              !decoded.isEmpty
        else { return nil }
        // Reject decoded strings containing raw control characters
        if decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) {
            return nil
        }
        return decoded
    }

    /// Percent-encodes non-ASCII characters (such as Chinese path/query segments) in a URL or text.
    static func encodeURLText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: ":/?#[]@!$&'()*+,;=%")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed),
              encoded != trimmed
        else { return nil }
        return encoded
    }

    /// Safe pure-Swift arithmetic evaluator for concise inline calculations (`+ - * / × ÷ ( ) %`).
    /// Requires at least one arithmetic operator so plain numbers / years / IDs are never matched.
    static func evaluateSimpleMath(_ raw: String) -> (expression: String, formattedResult: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 64, !trimmed.contains("\n") else { return nil }

        let normalized = trimmed
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "= "))

        let allowedChars = CharacterSet(charactersIn: "0123456789.+-*/()% ")
        guard normalized.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) else { return nil }

        // Reject date/phone-like patterns (`2026-12-02`, `138-0013-8000`) unless they use `*`, `/`, `+`, `%`, or `(`
        let hasStrongOp = normalized.contains(where: { "*+/()%".contains($0) })
        if !hasStrongOp {
            let parts = normalized.split(separator: "-")
            if parts.count >= 3 { return nil }
        }
        guard normalized.contains(where: { "+-*/%".contains($0) }) else { return nil }

        var parser = SimpleMathParser(normalized)
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              parser.operatorCount >= 1,
              value.isFinite,
              abs(value) < 1e15
        else { return nil }

        let normalizedValue = abs(value) < 1e-12 ? 0.0 : value
        let formatted: String
        if abs(normalizedValue - normalizedValue.rounded()) < 1e-9 {
            let roundedInt = normalizedValue.rounded()
            formatted = String(format: "%.0f", roundedInt == 0 ? 0.0 : roundedInt)
        } else {
            let rounded = (normalizedValue * 1_000_000).rounded() / 1_000_000
            let rawStr = String(format: "%.6f", rounded == 0 ? 0.0 : rounded)
            formatted = rawStr.replacingOccurrences(of: #"(\.\d*?[1-9])0+$|\.0+$"#, with: "$1", options: .regularExpression)
        }
        guard formatted != trimmed else { return nil }
        return (trimmed, formatted)
    }

    /// Formats a standalone valid JSON object or array cleanly with 2-space indentation.
    static func formatPrettyJSON(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.utf8.count <= 100_000 else { return nil }
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
        else { return nil }

        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let pretty = String(data: prettyData, encoding: .utf8)
        else { return nil }
        return pretty
    }

    /// Decodes a standalone Base64 / Base64URL string if it yields readable UTF-8 text.
    static func decodeReadableBase64(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count <= 8_192,
              !trimmed.contains(" "), !trimmed.contains("\n")
        else { return nil }

        // Avoid false positives on plain English words without base64 punctuation/digits/mixed-case
        let hasBase64Cue = trimmed.contains("=") || trimmed.contains("+") || trimmed.contains("/")
            || (trimmed.contains(where: \.isNumber) && trimmed.contains(where: \.isLetter))
            || (trimmed.contains(where: \.isUppercase) && trimmed.contains(where: \.isLowercase) && trimmed.count >= 12)
        guard hasBase64Cue else { return nil }

        var candidate = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = candidate.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            candidate.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: candidate),
              !data.isEmpty,
              let decoded = String(data: data, encoding: .utf8)
        else { return nil }

        let printableCount = decoded.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == "\n" || scalar == "\t" || scalar == "\r"
        }.count
        guard printableCount == decoded.unicodeScalars.count,
              decoded != trimmed,
              !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return decoded
    }

    /// Encodes text into standard Base64 UTF-8 string.
    static func encodeBase64(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 8_192 else { return nil }
        return Data(trimmed.utf8).base64EncodedString()
    }

    /// Joins soft single line-breaks (common in PDF/OCR excerpts) while preserving paragraph breaks (`\n\n`).
    static func stripLineBreaksForCopy(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n\n")
        let joined = paragraphs.map { para in
            let lines = para
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return "" }
            var acc = lines[0]
            for next in lines.dropFirst() {
                if acc.hasSuffix("-"), let firstScalar = next.unicodeScalars.first, CharacterSet.letters.contains(firstScalar) {
                    acc.removeLast()
                    acc.append(next)
                } else if shouldJoinWithoutSpace(prev: acc, next: next) {
                    acc.append(next)
                } else {
                    acc.append(" ")
                    acc.append(next)
                }
            }
            return acc
        }
        return joined.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func shouldJoinWithoutSpace(prev: String, next: String) -> Bool {
        guard let last = prev.unicodeScalars.last, let first = next.unicodeScalars.first else { return false }
        return isCJKScalar(last) || isCJKScalar(first)
    }

    private static func isCJKScalar(_ s: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
            || (0x3000...0x303F).contains(s.value) || (0xFF00...0xFFEF).contains(s.value)
    }

    static func formatRGBAndHSL(r: Int, g: Int, b: Int) -> (rgb: String, hsl: String) {
        let rgb = "rgb(\(r), \(g), \(b))"
        let rf = Double(r) / 255.0
        let gf = Double(g) / 255.0
        let bf = Double(b) / 255.0
        let maxC = max(rf, gf, bf)
        let minC = min(rf, gf, bf)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        let s: Double = delta == 0 ? 0 : delta / (1.0 - abs(2.0 * l - 1.0))
        var h: Double = 0
        if delta != 0 {
            if maxC == rf {
                h = 60.0 * (((gf - bf) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == gf {
                h = 60.0 * (((bf - rf) / delta) + 2.0)
            } else {
                h = 60.0 * (((rf - gf) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        let hsl = "hsl(\(Int(h.rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
        return (rgb, hsl)
    }

    static func formatCompactBeijingTime(unixSeconds: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: unixSeconds))
    }

    static func formatISO8601UTC(unixSeconds: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: Date(timeIntervalSince1970: unixSeconds))
    }
}

// MARK: - Pure Recursive-Descent Arithmetic Parser

private struct SimpleMathParser {
    private let chars: [Character]
    private var index = 0
    private(set) var operatorCount = 0

    init(_ input: String) {
        self.chars = Array(input)
    }

    var isAtEnd: Bool {
        var i = index
        while i < chars.count && chars[i] == " " { i += 1 }
        return i >= chars.count
    }

    mutating func parseExpression() -> Double? {
        guard var left = parseTerm() else { return nil }
        while true {
            skipSpaces()
            guard index < chars.count else { break }
            let op = chars[index]
            if op == "+" || op == "-" {
                index += 1
                operatorCount += 1
                guard let right = parseTerm() else { return nil }
                left = (op == "+") ? (left + right) : (left - right)
            } else {
                break
            }
        }
        return left
    }

    private mutating func parseTerm() -> Double? {
        guard var left = parseFactor() else { return nil }
        while true {
            skipSpaces()
            guard index < chars.count else { break }
            let op = chars[index]
            if op == "*" || op == "/" {
                index += 1
                operatorCount += 1
                guard let right = parseFactor() else { return nil }
                if op == "/" {
                    guard abs(right) > 1e-12 else { return nil }
                    left /= right
                } else {
                    left *= right
                }
            } else {
                break
            }
        }
        return left
    }

    private mutating func parseFactor() -> Double? {
        skipSpaces()
        guard index < chars.count else { return nil }

        if chars[index] == "+" {
            index += 1
            return parseFactor()
        }
        if chars[index] == "-" {
            index += 1
            guard let val = parseFactor() else { return nil }
            return -val
        }

        var value: Double
        if chars[index] == "(" {
            index += 1
            guard let inner = parseExpression() else { return nil }
            skipSpaces()
            guard index < chars.count && chars[index] == ")" else { return nil }
            index += 1
            value = inner
        } else {
            let start = index
            var seenDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    index += 1
                } else if c == "." && !seenDot {
                    seenDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard index > start, let parsed = Double(String(chars[start..<index])) else { return nil }
            value = parsed
        }

        skipSpaces()
        if index < chars.count && chars[index] == "%" {
            index += 1
            operatorCount += 1
            value /= 100.0
        }
        return value
    }

    private mutating func skipSpaces() {
        while index < chars.count && chars[index] == " " {
            index += 1
        }
    }
}

// MARK: - Smart Trailing Slot & "More" Menu Configuration

enum CustomCapsuleActionKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case openURL
    case aiPrompt

    var displayName: String {
        switch self {
        case .openURL: String(localized: "打开 URL 模板")
        case .aiPrompt: String(localized: "自定义 AI 提示词")
        }
    }
}

struct CustomCapsuleAction: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    var title: String
    var kind: CustomCapsuleActionKind
    /// URL template (`https://example.com/?q=%s`) or AI system instruction depending on `kind`.
    var payload: String
    var isEnabled: Bool

    init(
        id: String = UUID().uuidString,
        title: String,
        kind: CustomCapsuleActionKind,
        payload: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.payload = payload
        self.isEnabled = isEnabled
    }

    var iconSystemName: String {
        switch kind {
        case .openURL: "arrow.up.forward.app"
        case .aiPrompt: "wand.and.stars"
        }
    }

    /// Resolves a safe `http`/`https` URL for `.openURL` actions; returns `nil` for invalid templates.
    func resolvedURL(for selectedText: String) -> URL? {
        guard kind == .openURL else { return nil }
        var config = SearchEngineConfig.default
        guard case .valid = config.applyCustomTemplate(payload) else { return nil }
        return config.searchURL(for: selectedText)
    }
}

/// Categorized visual sections inside the borderless「更多 ▾」floating menu.
enum SmartMoreSection: String, CaseIterable, Equatable, Hashable, Sendable {
    case context
    case aiAndTranslate
    case utilities

    var title: String {
        switch self {
        case .context: String(localized: "智能识别")
        case .aiAndTranslate: String(localized: "快捷翻译与 AI")
        case .utilities: String(localized: "实用工具")
        }
    }
}

/// Built-in high-frequency mouse selection services users can toggle into「更多 ▾」with one click.
enum BuiltInSmartServicePreset: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case translateToEnglish
    case translateToChinese
    case fixGrammar
    case polishProfessional
    case summarizeBullets
    case translateToJapanese
    case explainCodeOrError

    var id: String { rawValue }

    static let defaultEnabled: [BuiltInSmartServicePreset] = [
        .translateToEnglish,
        .translateToChinese,
        .fixGrammar,
        .polishProfessional,
        .summarizeBullets,
    ]

    var title: String {
        switch self {
        case .translateToEnglish: String(localized: "译为地道英文")
        case .translateToChinese: String(localized: "译为简体中文")
        case .fixGrammar: String(localized: "语法纠错")
        case .polishProfessional: String(localized: "专业润色")
        case .summarizeBullets: String(localized: "提炼 3 条要点")
        case .translateToJapanese: String(localized: "译为自然日文")
        case .explainCodeOrError: String(localized: "代码 / 报错诊断")
        }
    }

    var shortHint: String {
        switch self {
        case .translateToEnglish: String(localized: "锁定目标语种 → English")
        case .translateToChinese: String(localized: "锁定目标语种 → 简体中文")
        case .fixGrammar: String(localized: "修正语法与拼写，方便替换原文")
        case .polishProfessional: String(localized: "保持原意，提升商务与专业表达")
        case .summarizeBullets: String(localized: "长文瞬间提炼核心结论")
        case .translateToJapanese: String(localized: "锁定目标语种 → 日本語")
        case .explainCodeOrError: String(localized: "解释代码逻辑或定位异常原因")
        }
    }

    var iconSystemName: String {
        switch self {
        case .translateToEnglish: "a.magnify"
        case .translateToChinese: "character.zh"
        case .fixGrammar: "checkmark.bubble"
        case .polishProfessional: "wand.and.stars"
        case .summarizeBullets: "list.bullet.rectangle.portrait"
        case .translateToJapanese: "character.ja"
        case .explainCodeOrError: "chevron.left.forwardslash.chevron.right"
        }
    }

    var operation: SmartTrailingOperation {
        switch self {
        case .translateToEnglish:
            .translateToLanguage(code: "en", displayName: "English")
        case .translateToChinese:
            .translateToLanguage(code: "zh-Hans", displayName: "简体中文")
        case .translateToJapanese:
            .translateToLanguage(code: "ja", displayName: "日本語")
        case .fixGrammar:
            .runCustomPrompt(
                title: title,
                instruction: "请修正上面文本的语法、拼写和语病，保持原意与原语种，直接输出修正后的最终文本（如原文本身无误请简要说明）。"
            )
        case .polishProfessional:
            .runCustomPrompt(
                title: title,
                instruction: "请将上面文本润色得更自然、简洁、专业，保持原意与原语种，直接给出可直接使用的改写版本。"
            )
        case .summarizeBullets:
            .runCustomPrompt(
                title: title,
                instruction: "请用最简洁的 3 条要点提炼上面内容的核心结论。"
            )
        case .explainCodeOrError:
            .runCustomPrompt(
                title: title,
                instruction: "请用清晰简洁的中文解释上面代码或报错信息的核心含义，并给出直接可执行的排查/修复建议。"
            )
        }
    }
}

/// Persistent settings for the dynamic trailing smart slot & "More ▾" dropdown menu.
struct SmartCapsuleConfig: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let `default` = SmartCapsuleConfig()
    static let disabled = SmartCapsuleConfig(isEnabled: false, showMoreOnPlainText: false)
    static let maxCustomActions = 3

    var isEnabled: Bool = true
    var showMoreOnPlainText: Bool = true
    var enableOpenURL: Bool = true
    var enableQRCode: Bool = true
    var enableCleanURL: Bool = true
    var enableURLCodec: Bool = true
    var enableFilePath: Bool = true
    var enableTimestamp: Bool = true
    var enableColor: Bool = true
    var enableMath: Bool = true
    var enableJSONAndBase64: Bool = true
    var enabledBuiltInServices: [BuiltInSmartServicePreset] = BuiltInSmartServicePreset.defaultEnabled
    var customActions: [CustomCapsuleAction] = []

    init(
        isEnabled: Bool = true,
        showMoreOnPlainText: Bool = true,
        enableOpenURL: Bool = true,
        enableQRCode: Bool = true,
        enableCleanURL: Bool = true,
        enableURLCodec: Bool = true,
        enableFilePath: Bool = true,
        enableTimestamp: Bool = true,
        enableColor: Bool = true,
        enableMath: Bool = true,
        enableJSONAndBase64: Bool = true,
        enabledBuiltInServices: [BuiltInSmartServicePreset] = BuiltInSmartServicePreset.defaultEnabled,
        customActions: [CustomCapsuleAction] = []
    ) {
        self.isEnabled = isEnabled
        self.showMoreOnPlainText = showMoreOnPlainText
        self.enableOpenURL = enableOpenURL
        self.enableQRCode = enableQRCode
        self.enableCleanURL = enableCleanURL
        self.enableURLCodec = enableURLCodec
        self.enableFilePath = enableFilePath
        self.enableTimestamp = enableTimestamp
        self.enableColor = enableColor
        self.enableMath = enableMath
        self.enableJSONAndBase64 = enableJSONAndBase64
        self.enabledBuiltInServices = enabledBuiltInServices
        self.customActions = customActions
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, showMoreOnPlainText, enableOpenURL, enableQRCode, enableCleanURL
        case enableURLCodec, enableFilePath, enableTimestamp, enableColor, enableMath
        case enableJSONAndBase64, enabledBuiltInServices, customActions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        showMoreOnPlainText = try c.decodeIfPresent(Bool.self, forKey: .showMoreOnPlainText) ?? true
        enableOpenURL = try c.decodeIfPresent(Bool.self, forKey: .enableOpenURL) ?? true
        enableQRCode = try c.decodeIfPresent(Bool.self, forKey: .enableQRCode) ?? true
        enableCleanURL = try c.decodeIfPresent(Bool.self, forKey: .enableCleanURL) ?? true
        enableURLCodec = try c.decodeIfPresent(Bool.self, forKey: .enableURLCodec) ?? true
        enableFilePath = try c.decodeIfPresent(Bool.self, forKey: .enableFilePath) ?? true
        enableTimestamp = try c.decodeIfPresent(Bool.self, forKey: .enableTimestamp) ?? true
        enableColor = try c.decodeIfPresent(Bool.self, forKey: .enableColor) ?? true
        enableMath = try c.decodeIfPresent(Bool.self, forKey: .enableMath) ?? true
        enableJSONAndBase64 = try c.decodeIfPresent(Bool.self, forKey: .enableJSONAndBase64) ?? true
        enabledBuiltInServices = try c.decodeIfPresent([BuiltInSmartServicePreset].self, forKey: .enabledBuiltInServices)
            ?? BuiltInSmartServicePreset.defaultEnabled
        customActions = try c.decodeIfPresent([CustomCapsuleAction].self, forKey: .customActions) ?? []
    }

    func isBuiltInServiceEnabled(_ preset: BuiltInSmartServicePreset) -> Bool {
        enabledBuiltInServices.contains(preset)
    }

    mutating func setBuiltInService(_ preset: BuiltInSmartServicePreset, enabled: Bool) {
        if enabled {
            if !enabledBuiltInServices.contains(preset) {
                enabledBuiltInServices.append(preset)
            }
        } else {
            enabledBuiltInServices.removeAll { $0 == preset }
        }
    }
}

// MARK: - Smart Trailing Slot Action Model & Resolver

struct SmartColorSwatch: Equatable, Hashable, Sendable {
    let red: Int
    let green: Int
    let blue: Int
}

enum SmartTrailingOperation: Equatable, Hashable, Sendable {
    case openURL(URL)
    case openMultipleURLs([URL])
    case showQRCode(payload: String, displaySubtitle: String)
    case copyText(value: String, toastMessage: String)
    case revealInFinder(path: String)
    case openInTerminal(path: String)
    case translateToLanguage(code: String, displayName: String)
    case runCustomPrompt(title: String, instruction: String)
}

struct SmartTrailingAction: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let iconSystemName: String
    let swatch: SmartColorSwatch?
    let section: SmartMoreSection
    let operation: SmartTrailingOperation

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        iconSystemName: String,
        swatch: SmartColorSwatch? = nil,
        section: SmartMoreSection = .context,
        operation: SmartTrailingOperation
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.swatch = swatch
        self.section = section
        self.operation = operation
    }
}

struct SmartTrailingResolution: Equatable, Sendable {
    static let empty = SmartTrailingResolution(primary: nil, moreItems: [])

    let primary: SmartTrailingAction?
    /// Items ordered strictly by section (`.context` → `.aiAndTranslate` → `.utilities`)
    /// so visual top-to-bottom order matches `1...9` keyboard shortcuts 1:1.
    let moreItems: [SmartTrailingAction]

    var hasAnySlot: Bool {
        primary != nil || !moreItems.isEmpty
    }

    var hasContextualPrimary: Bool {
        primary != nil
    }

    /// Groups `moreItems` by section preserving exact `1...N` global indices for keyboard badges.
    var sectionedMoreItems: [(section: SmartMoreSection, entries: [(index: Int, action: SmartTrailingAction)])] {
        var result: [(SmartMoreSection, [(Int, SmartTrailingAction)])] = []
        for section in SmartMoreSection.allCases {
            let entries = moreItems.enumerated()
                .filter { $0.element.section == section }
                .map { ($0.offset, $0.element) }
            if !entries.isEmpty {
                result.append((section, entries))
            }
        }
        return result
    }
}

/// Pure, zero-latency (<1ms) contextual resolver for the trailing smart slot + "More ▾" dropdown.
enum SmartTrailingResolver {
    static func resolve(
        for rawText: String,
        config: SmartCapsuleConfig = .default
    ) -> SmartTrailingResolution {
        guard config.isEnabled else { return .empty }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let urls = LocalMicroDataDetector.detectAllURLs(in: trimmed)
        let microItems = LocalMicroDataDetector.detect(in: trimmed)

        var primary: SmartTrailingAction?
        var moreItems: [SmartTrailingAction] = []
        var seenMoreIDs = Set<String>()

        func appendMore(_ action: SmartTrailingAction) {
            if let primary, primary.id == action.id { return }
            if seenMoreIDs.insert(action.id).inserted {
                moreItems.append(action)
            }
        }

        // 1. URL context (highest priority when URL or bare domain is selected)
        if let firstURL = urls.first {
            let host = firstURL.host ?? firstURL.absoluteString
            if config.enableOpenURL {
                primary = SmartTrailingAction(
                    id: "open-url:\(firstURL.absoluteString)",
                    title: String(localized: "打开链接"),
                    subtitle: host,
                    iconSystemName: "safari",
                    operation: .openURL(firstURL)
                )
            }

            if config.enableQRCode {
                let readableSub = LocalMicroDataDetector.decodeChineseURL(firstURL.absoluteString) ?? firstURL.absoluteString
                appendMore(
                    SmartTrailingAction(
                        id: "qr-code",
                        title: String(localized: "生成二维码"),
                        subtitle: host,
                        iconSystemName: "qrcode",
                        operation: .showQRCode(payload: firstURL.absoluteString, displaySubtitle: readableSub)
                    )
                )
            }

            if config.enableURLCodec {
                if let decoded = LocalMicroDataDetector.decodeChineseURL(firstURL.absoluteString) {
                    appendMore(
                        SmartTrailingAction(
                            id: "decode-chinese-url",
                            title: String(localized: "转为中文可读 URL"),
                            subtitle: decoded,
                            iconSystemName: "character.textbox",
                            operation: .copyText(value: decoded, toastMessage: String(localized: "已复制中文 URL"))
                        )
                    )
                } else if let encoded = LocalMicroDataDetector.encodeURLText(trimmed), trimmed.contains(where: { !$0.isASCII }) {
                    appendMore(
                        SmartTrailingAction(
                            id: "encode-url",
                            title: String(localized: "URL 百分号编码"),
                            subtitle: encoded,
                            iconSystemName: "percent",
                            operation: .copyText(value: encoded, toastMessage: String(localized: "已复制编码 URL"))
                        )
                    )
                }
            }

            if config.enableCleanURL, let cleaned = LocalMicroDataDetector.cleanTrackingURL(firstURL) {
                appendMore(
                    SmartTrailingAction(
                        id: "clean-url",
                        title: String(localized: "净链复制（去 \(cleaned.removedCount) 项追踪）"),
                        subtitle: cleaned.cleaned,
                        iconSystemName: "sparkles",
                        operation: .copyText(value: cleaned.cleaned, toastMessage: String(localized: "已复制净化链接"))
                    )
                )
            }

            let mdTitle = LocalMicroDataDetector.decodeChineseURL(host) ?? host
            let mdLink = "[\(mdTitle)](\(firstURL.absoluteString))"
            appendMore(
                SmartTrailingAction(
                    id: "copy-markdown-link",
                    title: String(localized: "复制为 Markdown 链接"),
                    subtitle: mdLink,
                    iconSystemName: "link.badge.plus",
                    operation: .copyText(value: mdLink, toastMessage: String(localized: "已复制 Markdown 链接"))
                )
            )

            if urls.count > 1, config.enableOpenURL {
                appendMore(
                    SmartTrailingAction(
                        id: "open-all-urls",
                        title: String(localized: "批量打开全部 \(urls.count) 个链接"),
                        subtitle: urls.compactMap(\.host).prefix(3).joined(separator: ", "),
                        iconSystemName: "square.stack.3d.up",
                        operation: .openMultipleURLs(urls)
                    )
                )
            }
        }

        // 2. Local File Path context
        if primary == nil, config.enableFilePath,
           let pathItem = microItems.first(where: { if case .filePath = $0 { return true }; return false }),
           case let .filePath(rawPath, expandedPath) = pathItem
        {
            primary = SmartTrailingAction(
                id: "reveal-finder:\(expandedPath)",
                title: String(localized: "访达定位"),
                subtitle: rawPath,
                iconSystemName: "folder",
                operation: .revealInFinder(path: expandedPath)
            )
            appendMore(
                SmartTrailingAction(
                    id: "copy-expanded-path",
                    title: String(localized: "复制完整路径"),
                    subtitle: expandedPath,
                    iconSystemName: "doc.on.doc",
                    operation: .copyText(value: expandedPath, toastMessage: String(localized: "已复制完整路径"))
                )
            )
            appendMore(
                SmartTrailingAction(
                    id: "open-in-terminal",
                    title: String(localized: "在终端打开目录"),
                    subtitle: (expandedPath as NSString).deletingLastPathComponent,
                    iconSystemName: "terminal",
                    operation: .openInTerminal(path: expandedPath)
                )
            )
        }

        // 3. HEX Color context
        if primary == nil, config.enableColor,
           let colorItem = microItems.first(where: { if case .hexColor = $0 { return true }; return false }),
           case let .hexColor(_, normalizedHex, r, g, b) = colorItem
        {
            let converted = LocalMicroDataDetector.formatRGBAndHSL(r: r, g: g, b: b)
            primary = SmartTrailingAction(
                id: "copy-color:\(normalizedHex)",
                title: normalizedHex,
                subtitle: converted.rgb,
                iconSystemName: "paintpalette",
                swatch: SmartColorSwatch(red: r, green: g, blue: b),
                operation: .copyText(value: normalizedHex, toastMessage: String(localized: "已复制 \(normalizedHex)"))
            )
            appendMore(
                SmartTrailingAction(
                    id: "copy-rgb",
                    title: String(localized: "复制 RGB"),
                    subtitle: converted.rgb,
                    iconSystemName: "eyedropper",
                    operation: .copyText(value: converted.rgb, toastMessage: String(localized: "已复制 \(converted.rgb)"))
                )
            )
            appendMore(
                SmartTrailingAction(
                    id: "copy-hsl",
                    title: String(localized: "复制 HSL"),
                    subtitle: converted.hsl,
                    iconSystemName: "slider.horizontal.3",
                    operation: .copyText(value: converted.hsl, toastMessage: String(localized: "已复制 \(converted.hsl)"))
                )
            )
        }

        // 4. Unix Timestamp context
        if primary == nil, config.enableTimestamp,
           let tsItem = microItems.first(where: { if case .unixTimestamp = $0 { return true }; return false }),
           case let .unixTimestamp(rawTS, formattedCST, isMs) = tsItem,
           let numeric = Double(rawTS)
        {
            let unixSeconds = isMs ? numeric / 1000.0 : numeric
            let compact = LocalMicroDataDetector.formatCompactBeijingTime(unixSeconds: unixSeconds)
            let isoUTC = LocalMicroDataDetector.formatISO8601UTC(unixSeconds: unixSeconds)
            primary = SmartTrailingAction(
                id: "copy-ts:\(rawTS)",
                title: compact,
                subtitle: formattedCST,
                iconSystemName: "clock",
                operation: .copyText(value: formattedCST, toastMessage: String(localized: "已复制 \(formattedCST)"))
            )
            appendMore(
                SmartTrailingAction(
                    id: "copy-ts-iso",
                    title: String(localized: "复制 ISO 8601 (UTC)"),
                    subtitle: isoUTC,
                    iconSystemName: "globe",
                    operation: .copyText(value: isoUTC, toastMessage: String(localized: "已复制 ISO 时间"))
                )
            )
        }

        // 5. Simple Math Expression context
        if primary == nil, config.enableMath,
           let math = LocalMicroDataDetector.evaluateSimpleMath(trimmed)
        {
            primary = SmartTrailingAction(
                id: "copy-math:\(math.formattedResult)",
                title: "= \(math.formattedResult)",
                subtitle: "\(math.expression) = \(math.formattedResult)",
                iconSystemName: "equal.circle",
                operation: .copyText(value: math.formattedResult, toastMessage: String(localized: "已复制结果 \(math.formattedResult)"))
            )
            appendMore(
                SmartTrailingAction(
                    id: "copy-math-equation",
                    title: String(localized: "复制完整等式"),
                    subtitle: "\(math.expression) = \(math.formattedResult)",
                    iconSystemName: "function",
                    operation: .copyText(value: "\(math.expression) = \(math.formattedResult)", toastMessage: String(localized: "已复制等式"))
                )
            )
        }

        // 6. Percent-encoded Chinese text / JSON / Base64
        if primary == nil, config.enableURLCodec,
           let decoded = LocalMicroDataDetector.decodeChineseURL(trimmed)
        {
            primary = SmartTrailingAction(
                id: "decode-chinese-url",
                title: String(localized: "解码中文"),
                subtitle: decoded,
                iconSystemName: "character.textbox",
                operation: .copyText(value: decoded, toastMessage: String(localized: "已复制解码文本"))
            )
        }

        if primary == nil, config.enableJSONAndBase64,
           let prettyJSON = LocalMicroDataDetector.formatPrettyJSON(trimmed)
        {
            primary = SmartTrailingAction(
                id: "format-json",
                title: String(localized: "格式化 JSON"),
                subtitle: String(localized: "2 空格缩进 · 键排序"),
                iconSystemName: "curlybraces",
                operation: .copyText(value: prettyJSON, toastMessage: String(localized: "已复制格式化 JSON"))
            )
        }

        if primary == nil, config.enableJSONAndBase64,
           let decodedB64 = LocalMicroDataDetector.decodeReadableBase64(trimmed)
        {
            primary = SmartTrailingAction(
                id: "decode-base64",
                title: String(localized: "Base64 解码"),
                subtitle: decodedB64,
                iconSystemName: "lock.open",
                operation: .copyText(value: decodedB64, toastMessage: String(localized: "已复制 Base64 解码结果"))
            )
        }

        // 7. Universal "More ▾" utilities, built-in AI/translation presets & custom actions
        let shouldPopulateUniversalMore = (primary != nil) || config.showMoreOnPlainText
        if shouldPopulateUniversalMore {
            // 7a. Built-in quick translation & AI writing presets (section: .aiAndTranslate)
            for preset in BuiltInSmartServicePreset.allCases where config.isBuiltInServiceEnabled(preset) {
                appendMore(
                    SmartTrailingAction(
                        id: "preset:\(preset.rawValue)",
                        title: preset.title,
                        subtitle: preset.shortHint,
                        iconSystemName: preset.iconSystemName,
                        section: .aiAndTranslate,
                        operation: preset.operation
                    )
                )
            }

            // 7b. User custom actions (AI prompts in .aiAndTranslate, URL templates in .utilities)
            for custom in config.customActions.prefix(SmartCapsuleConfig.maxCustomActions) where custom.isEnabled {
                let cleanTitle = custom.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPayload = custom.payload.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTitle.isEmpty, !cleanPayload.isEmpty else { continue }
                switch custom.kind {
                case .openURL:
                    if let targetURL = custom.resolvedURL(for: trimmed) {
                        appendMore(
                            SmartTrailingAction(
                                id: "custom:\(custom.id)",
                                title: cleanTitle,
                                subtitle: targetURL.host ?? cleanPayload,
                                iconSystemName: custom.iconSystemName,
                                section: .utilities,
                                operation: .openURL(targetURL)
                            )
                        )
                    }
                case .aiPrompt:
                    appendMore(
                        SmartTrailingAction(
                            id: "custom:\(custom.id)",
                            title: cleanTitle,
                            subtitle: String(cleanPayload.prefix(44)),
                            iconSystemName: custom.iconSystemName,
                            section: .aiAndTranslate,
                            operation: .runCustomPrompt(title: cleanTitle, instruction: cleanPayload)
                        )
                    )
                }
            }

            // 7c. Practical utilities (section: .utilities)
            if config.enableQRCode && trimmed.utf8.count <= 1_800 {
                let previewSub = String(trimmed.prefix(48))
                appendMore(
                    SmartTrailingAction(
                        id: "qr-code",
                        title: String(localized: "生成二维码"),
                        subtitle: previewSub,
                        iconSystemName: "qrcode",
                        section: .utilities,
                        operation: .showQRCode(payload: trimmed, displaySubtitle: trimmed)
                    )
                )
            }

            if trimmed.contains("\n") {
                let unwrapped = LocalMicroDataDetector.stripLineBreaksForCopy(trimmed)
                if unwrapped != trimmed {
                    appendMore(
                        SmartTrailingAction(
                            id: "copy-unwrapped",
                            title: String(localized: "去换行纯文本复制"),
                            subtitle: String(unwrapped.prefix(44)),
                            iconSystemName: "text.alignleft",
                            section: .utilities,
                            operation: .copyText(value: unwrapped, toastMessage: String(localized: "已去换行复制"))
                        )
                    )
                }
            }

            if config.enableURLCodec, urls.isEmpty {
                if let decoded = LocalMicroDataDetector.decodeChineseURL(trimmed) {
                    appendMore(
                        SmartTrailingAction(
                            id: "decode-chinese-url",
                            title: String(localized: "URL 解码为中文"),
                            subtitle: String(decoded.prefix(48)),
                            iconSystemName: "character.textbox",
                            section: .utilities,
                            operation: .copyText(value: decoded, toastMessage: String(localized: "已复制解码文本"))
                        )
                    )
                } else if trimmed.contains(where: { !$0.isASCII }),
                          trimmed.count <= 512,
                          let encoded = LocalMicroDataDetector.encodeURLText(trimmed)
                {
                    appendMore(
                        SmartTrailingAction(
                            id: "encode-url",
                            title: String(localized: "URL 编码"),
                            subtitle: String(encoded.prefix(48)),
                            iconSystemName: "percent",
                            section: .utilities,
                            operation: .copyText(value: encoded, toastMessage: String(localized: "已复制 URL 编码"))
                        )
                    )
                }
            }

            if config.enableJSONAndBase64, trimmed.count <= 512,
               let b64 = LocalMicroDataDetector.encodeBase64(trimmed)
            {
                appendMore(
                    SmartTrailingAction(
                        id: "encode-base64",
                        title: String(localized: "Base64 编码"),
                        subtitle: String(b64.prefix(40)),
                        iconSystemName: "lock",
                        section: .utilities,
                        operation: .copyText(value: b64, toastMessage: String(localized: "已复制 Base64 编码"))
                    )
                )
            }
        }

        // Normalize ordering strictly by section (.context -> .aiAndTranslate -> .utilities)
        // so visual sections align 1:1 with keyboard shortcuts 1...9.
        let orderedMore = SmartMoreSection.allCases.flatMap { section in
            moreItems.filter { $0.section == section }
        }

        return SmartTrailingResolution(primary: primary, moreItems: orderedMore)
    }
}
