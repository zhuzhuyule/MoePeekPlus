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
}
