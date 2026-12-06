import AppKit
import Defaults
import Foundation

/// Reference conversion for a secondary commonly-used currency (e.g. USD / EUR / CNY).
struct CurrencyReferenceConversion: Identifiable, Equatable, Hashable, Sendable {
    let currencyCode: String
    let formattedDisplay: String

    var id: String { currencyCode }
}

/// Compact zero-latency local micro-data items detected directly from source text without LLM calls.
enum LocalMicroDataItem: Identifiable, Equatable, Sendable {
    case unixTimestamp(raw: String, formattedBeijingTime: String, isMilliseconds: Bool)
    case hexColor(raw: String, normalizedHex: String, red: Int, green: Int, blue: Int)
    case url(raw: String, normalizedURL: String)
    case filePath(raw: String, expandedPath: String)
    case currency(
        raw: String,
        sourceCurrency: String,
        targetCurrency: String,
        convertedDisplay: String,
        references: [CurrencyReferenceConversion] = []
    )
    case unitConversion(raw: String, convertedDisplay: String)
    case mathResult(expression: String, formattedResult: String)
    case address(raw: String, normalizedAddress: String)
    case jwtToken(summary: String, formattedJSON: String)
    case cronExpression(raw: String, humanReadable: String)

    var id: String {
        switch self {
        case let .unixTimestamp(raw, _, _): "ts:\(raw)"
        case let .hexColor(_, hex, _, _, _): "hex:\(hex)"
        case let .url(_, normalized): "url:\(normalized)"
        case let .filePath(raw, _): "path:\(raw)"
        case let .currency(raw, _, _, _, _): "fx:\(raw)"
        case let .unitConversion(raw, _): "unit:\(raw)"
        case let .mathResult(expression, _): "math:\(expression)"
        case let .address(_, normalized): "addr:\(normalized.lowercased())"
        case let .jwtToken(summary, _): "jwt:\(summary)"
        case let .cronExpression(raw, _): "cron:\(raw)"
        }
    }

    var badgeLabel: String {
        switch self {
        case let .unixTimestamp(_, _, isMs): isMs ? "时间戳(ms)" : "时间戳(s)"
        case .hexColor: "颜色"
        case .url: "链接"
        case .filePath: "路径"
        case .currency: "汇率"
        case .unitConversion: "换算"
        case .mathResult: "算式"
        case .address: "地址"
        case .jwtToken: "JWT"
        case .cronExpression: "Cron"
        }
    }

    var displayValue: String {
        switch self {
        case let .unixTimestamp(_, formatted, _): formatted
        case let .hexColor(_, hex, r, g, b): "\(hex) · rgb(\(r), \(g), \(b))"
        case let .url(_, normalized): normalized
        case let .filePath(raw, _): raw
        case let .currency(raw, _, _, converted, _): "\(raw) ≈ \(converted)"
        case let .unitConversion(raw, converted): "\(raw) ≈ \(converted)"
        case let .mathResult(expression, formatted): "\(expression) = \(formatted)"
        case let .address(_, normalized): normalized
        case let .jwtToken(summary, _): summary
        case let .cronExpression(_, readable): readable
        }
    }

    var copyValue: String {
        switch self {
        case let .unixTimestamp(_, formatted, _): formatted
        case let .hexColor(_, hex, r, g, b): "\(hex) rgb(\(r), \(g), \(b))"
        case let .url(_, normalized): normalized
        case let .filePath(_, expanded): expanded
        case let .currency(_, _, _, converted, _): converted
        case let .unitConversion(_, converted): converted
        case let .mathResult(_, formatted): formatted
        case let .address(_, normalized): normalized
        case let .jwtToken(_, formattedJSON): formattedJSON
        case let .cronExpression(_, readable): readable
        }
    }

    var iconSystemName: String {
        switch self {
        case .unixTimestamp: "clock"
        case .hexColor: "paintpalette"
        case .url: "link"
        case .filePath: "folder"
        case .currency: "yensign.circle"
        case .unitConversion: "ruler"
        case .mathResult: "equal.circle"
        case .address: "mappin.and.ellipse"
        case .jwtToken: "key.viewfinder"
        case .cronExpression: "calendar.badge.clock"
        }
    }

    /// True when copying this item's value should carry `ConcealedType` / `TransientType` pasteboard markers.
    var isSensitiveCopy: Bool {
        if case .jwtToken = self { return true }
        return false
    }
}

/// Zero-latency local text statistics (character count, CJK, English words, lines, estimated LLM tokens).
struct LocalTextMetrics: Equatable, Sendable {
    let characterCount: Int
    let nonWhitespaceCount: Int
    let cjkCount: Int
    let latinWordCount: Int
    let lineCount: Int
    let estimatedTokens: Int

    static func analyze(_ text: String) -> LocalTextMetrics {
        guard !text.isEmpty else {
            return LocalTextMetrics(
                characterCount: 0,
                nonWhitespaceCount: 0,
                cjkCount: 0,
                latinWordCount: 0,
                lineCount: 0,
                estimatedTokens: 0
            )
        }

        var charCount = 0
        var nonWSCount = 0
        var cjk = 0
        var latinWords = 0
        var otherNonWS = 0
        var inLatinWord = false
        var lines = 1

        for ch in text {
            charCount += 1
            if ch == "\n" {
                lines += 1
            }
            if ch.isWhitespace || ch.isNewline {
                inLatinWord = false
                continue
            }
            nonWSCount += 1

            let isCJK = ch.unicodeScalars.contains { s in
                (0x4E00...0x9FFF).contains(s.value)
                    || (0x3400...0x4DBF).contains(s.value)
                    || (0x3040...0x30FF).contains(s.value)
                    || (0xAC00...0xD7AF).contains(s.value)
            }
            if isCJK {
                cjk += 1
                inLatinWord = false
            } else if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "'") {
                if !inLatinWord {
                    latinWords += 1
                    inLatinWord = true
                }
            } else {
                inLatinWord = false
                otherNonWS += 1
            }
        }

        // Fast conservative LLM token estimator (aligned with GPT-4o / Claude / Gemini BPE averages):
        // ~1.0 tok per CJK char, ~1.3 tok per Latin word, ~0.45 tok per punctuation/symbol.
        let rawEstimate = Double(cjk) * 1.0 + Double(latinWords) * 1.3 + Double(otherNonWS) * 0.45
        let estTokens = nonWSCount == 0 ? 0 : max(1, Int(ceil(rawEstimate)))

        return LocalTextMetrics(
            characterCount: charCount,
            nonWhitespaceCount: nonWSCount,
            cjkCount: cjk,
            latinWordCount: latinWords,
            lineCount: lines,
            estimatedTokens: estTokens
        )
    }

    var compactBadge: String {
        String(localized: "\(characterCount) 字 · ~\(estimatedTokens) tok")
    }

    var detailedTooltip: String {
        String(
            localized: "\(characterCount) 字符（非空 \(nonWhitespaceCount)）· 中日韩 \(cjkCount) · 英文词 \(latinWordCount) · \(lineCount) 行 · 预估 ~\(estimatedTokens) tokens"
        )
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

    static func detect(
        in text: String,
        maxItems: Int = 8,
        rateStore: ExchangeRateStore = .shared
    ) -> [LocalMicroDataItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxItems > 0 else { return [] }

        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        func dedup(_ items: [LocalMicroDataItem]) -> [LocalMicroDataItem] {
            var seen = Set<String>()
            return items.filter { seen.insert($0.id).inserted }
        }

        // 1. Unix Timestamps (10-digit seconds or 13-digit milliseconds, 2001..2049)
        var timestampBucket: [LocalMicroDataItem] = []
        let timestampMatches = timestampRegex.matches(in: trimmed, range: fullRange)
        for match in timestampMatches {
            guard timestampBucket.count < maxItems,
                  let range = Range(match.range(at: 1), in: trimmed)
            else { continue }
            let raw = String(trimmed[range])
            if let item = parseUnixTimestamp(raw) {
                timestampBucket.append(item)
            }
        }
        timestampBucket = dedup(timestampBucket)

        // 2. HEX Colors (#RRGGBB or #RGB)
        var hexBucket: [LocalMicroDataItem] = []
        for match in hexColorRegex.matches(in: trimmed, range: fullRange) {
            guard hexBucket.count < maxItems,
                  let wholeRange = Range(match.range(at: 0), in: trimmed),
                  let digitsRange = Range(match.range(at: 1), in: trimmed)
            else { continue }
            let raw = String(trimmed[wholeRange])
            let digits = String(trimmed[digitsRange])
            if let item = parseHexColor(raw: raw, digits: digits) {
                hexBucket.append(item)
            }
        }
        hexBucket = dedup(hexBucket)

        // 3. URLs (http:// or https://)
        var urlBucket: [LocalMicroDataItem] = []
        let urlMatches = urlRegex.matches(in: trimmed, range: fullRange)
        for match in urlMatches {
            guard urlBucket.count < maxItems,
                  let range = Range(match.range(at: 0), in: trimmed)
            else { continue }
            var candidate = String(trimmed[range])
            while let last = candidate.last, ".,;:!?".contains(last) {
                candidate.removeLast()
            }
            if let url = URL(string: candidate), url.host != nil {
                urlBucket.append(.url(raw: candidate, normalizedURL: url.absoluteString))
            }
        }
        urlBucket = dedup(urlBucket)

        // 4. Local File Paths (/... or ~/...)
        var filePathBucket: [LocalMicroDataItem] = []
        let matchedURLRanges = urlMatches.map(\.range)
        let filePathMatches = filePathRegex.matches(in: trimmed, range: fullRange)
        var matchedFilePathRanges: [NSRange] = []
        for match in filePathMatches {
            guard filePathBucket.count < maxItems else { break }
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
            matchedFilePathRanges.append(matchRange)
            filePathBucket.append(.filePath(raw: rawPath, expandedPath: expanded))
        }

        // Also support standalone generic absolute POSIX paths like `/data/logs/app.log`
        if filePathBucket.count < maxItems,
           !trimmed.contains("\n"),
           !trimmed.contains(" "),
           trimmed.hasPrefix("/"),
           trimmed.count >= 4,
           trimmed.filter({ $0 == "/" }).count >= 2,
           !trimmed.hasPrefix("//")
        {
            filePathBucket.append(.filePath(raw: trimmed, expandedPath: trimmed))
        }
        filePathBucket = dedup(filePathBucket)

        // 5. JWT Token (standalone base64url header.payload.signature)
        var jwtBucket: [LocalMicroDataItem] = []
        if let jwt = decodeJWT(trimmed) {
            jwtBucket.append(.jwtToken(summary: jwt.summary, formattedJSON: jwt.formattedJSON))
        }

        // 6. Cron Expression (standalone 5-field cron)
        var cronBucket: [LocalMicroDataItem] = []
        if let readableCron = explainCron(trimmed) {
            cronBucket.append(.cronExpression(raw: trimmed, humanReadable: readableCron))
        }

        // 7. Inline arithmetic expression (standalone or embedded in multi-line OCR text)
        let excludedMathRanges = matchedURLRanges + matchedFilePathRanges + timestampMatches.map(\.range)
        let mathBucket = dedup(
            detectMathResults(in: trimmed, excludingRanges: excludedMathRanges, maxCount: min(maxItems, 3))
                .map { .mathResult(expression: $0.expression, formattedResult: $0.formattedResult) }
        )

        // 8. Currency / FX conversion (all non-overlapping prices, <1ms snapshot read)
        let fxList = detectCurrencyConversions(
            in: trimmed,
            maxCount: maxItems,
            rateStore: rateStore
        )
        let currencyBucket = dedup(
            fxList.map { fx in
                .currency(
                    raw: fx.raw,
                    sourceCurrency: fx.sourceCurrency,
                    targetCurrency: fx.targetCurrency,
                    convertedDisplay: fx.convertedDisplay,
                    references: fx.references
                )
            }
        )

        // 9. Physical Addresses (zero-latency native NSDataDetector)
        let addressBucket = dedup(
            detectAddresses(in: trimmed, maxCount: min(maxItems, 3))
                .map { .address(raw: $0.raw, normalizedAddress: $0.normalizedAddress) }
        )

        // 10. Common Unit conversion (°F↔°C, in/ft/mi/lb/oz/gal)
        var unitBucket: [LocalMicroDataItem] = []
        if let unit = detectUnitConversion(in: trimmed) {
            unitBucket.append(.unitConversion(raw: unit.raw, convertedDisplay: unit.convertedDisplay))
        }

        // Round-robin merge across non-empty category buckets so coexisting categories
        // (currency, address, math, URL, filePath, etc.) are never starved by a single noisy category.
        let orderedBuckets: [[LocalMicroDataItem]] = [
            timestampBucket,
            hexBucket,
            urlBucket,
            filePathBucket,
            jwtBucket,
            cronBucket,
            mathBucket,
            currencyBucket,
            addressBucket,
            unitBucket,
        ].filter { !$0.isEmpty }

        var results: [LocalMicroDataItem] = []
        var seen = Set<String>()
        var round = 0
        while results.count < maxItems {
            var addedInRound = false
            for bucket in orderedBuckets {
                guard results.count < maxItems else { break }
                guard round < bucket.count else { continue }
                let item = bucket[round]
                if seen.insert(item.id).inserted {
                    results.append(item)
                    addedInRound = true
                }
            }
            if !addedInRound { break }
            round += 1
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
    /// Only recognized as bare URLs when accompanied by a `/` path, `www.` prefix, or ≥3 domain labels (e.g. `api.example.cc`).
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
    /// callers should only pass this to `revealInFinderAndActivate(_:)` / `NSWorkspace.shared.activateFileViewerSelecting([url])`.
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

    /// Reveals `target` in Finder and explicitly brings Finder to the foreground so opening/revealing
    /// from a non-activating `LSUIElement` floating panel never leaves Finder hidden behind other apps.
    @MainActor
    static func revealInFinderAndActivate(
        _ target: URL,
        selectInViewer: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        activateRunningFinder: () -> Bool = {
            NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.finder")
                .first?
                .activate(options: [.activateAllWindows]) ?? false
        },
        finderApplicationURL: () -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
        },
        openApplication: (URL, NSWorkspace.OpenConfiguration) -> Void = { url, config in
            NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
        }
    ) {
        selectInViewer([target])
        _ = activateRunningFinder()
        if let finderURL = finderApplicationURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            openApplication(finderURL, config)
        }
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

    /// Builds a properly percent-encoded Apple Maps search URL for a physical address.
    static func appleMapsURL(for address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(string: "http://maps.apple.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return components?.url
    }

    private static let addressStreetCueRegex = try! NSRegularExpression(
        pattern: #"(?:\b(?:St|Street|Ave|Avenue|Rd|Road|Blvd|Boulevard|Way|Dr|Drive|Ln|Lane|Ct|Court|Pl|Place|Pkwy|Parkway|Hwy|Highway|Suite|Ste|Apt|Floor)\b|[省市区县镇乡村路街道巷弄号栋座楼层大厦广场中心园])"#,
        options: [.caseInsensitive]
    )

    private static let chineseAddressCandidateRegex = try! NSRegularExpression(
        pattern: #"[\p{Han}]{2,6}(?:省|自治区|特别行政区|市|自治州|区|县|旗)[\p{Han}A-Za-z0-9\-·（）()]{1,48}?(?:号院|号楼|号|栋|幢|座|单元|楼|层|室|大厦|广场|中心|科技园|软件园|产业园|工业园|园区|园|小区|公寓|花园|大街|大道|公路|马路|步行街|环路|路|街|巷|弄|胡同|道|村)(?:[\p{Han}A-Za-z0-9\-]{0,16}(?:号院|号楼|号|栋|幢|座|单元|楼|层|室|大厦|广场|中心|园))*"#
    )

    private static let chineseAddressAdminLevel1Regex = try! NSRegularExpression(
        pattern: #"[\p{Han}]{2,5}(?:省|自治区|特别行政区)"#
    )

    private static let chineseAddressAdminCityRegex = try! NSRegularExpression(
        pattern: #"[\p{Han}]{2,5}(?:市|自治州|盟)"#
    )

    private static let chineseAddressAdminDistrictRegex = try! NSRegularExpression(
        pattern: #"[\p{Han}]{2,6}(?:新区|高新区|开发区|工业园区|区|县|旗|街道|镇|乡)"#
    )

    private static let chineseAddressRoadRegex = try! NSRegularExpression(
        pattern: #"[\p{Han}A-Za-z0-9]{1,12}(?:大街|大道|公路|马路|步行街|环路|路|街|巷|弄|胡同|道)"#
    )

    private static let chineseAddressBuildingOrNumberRegex = try! NSRegularExpression(
        pattern: #"(?:\d+[A-Za-z]?(?:号院|号楼|号|栋|幢|座|单元|楼|层|室)|[\p{Han}A-Za-z0-9]{1,12}(?:号院|号楼|大厦|广场|中心|科技园|软件园|产业园|工业园|园区|小区|公寓|花园))"#
    )

    private static let chineseAddressLeadingPrefixes: [String] = [
        "收货地址", "联系地址", "办公地址", "公司地址", "详细地址", "家庭地址",
        "通讯地址", "邮寄地址", "发货地址", "退货地址", "请寄到", "请发往", "请送到",
        "地址", "位于", "寄到", "寄往", "发往", "送到", "前往", "住在", "来到", "去往", "我在",
        "在", "到", "去", "住"
    ]

    /// Zero-latency local physical address detector backed by Apple's native `NSDataDetector`,
    /// supplemented by a locale-independent structured Chinese address fallback so Chinese addresses
    /// are reliably detected even under `en_US` / non-Chinese macOS system locales.
    static func detectAddresses(in text: String, maxCount: Int = 3) -> [(raw: String, normalizedAddress: String)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 4_000, maxCount > 0 else { return [] }

        let nsTrimmed = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsTrimmed.length)
        var results: [(raw: String, normalizedAddress: String)] = []
        var seen = Set<String>()
        var matchedRanges: [NSRange] = []

        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) {
            for match in detector.matches(in: trimmed, options: [], range: fullRange) {
                guard results.count < maxCount,
                      match.resultType == .address,
                      match.range.location != NSNotFound,
                      match.range.location + match.range.length <= nsTrimmed.length
                else { continue }

                let rawSlice = nsTrimmed.substring(with: match.range)
                let normalized = rawSlice
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                    .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?。，；：！？")))

                guard normalized.count >= 6 else { continue }
                let lower = normalized.lowercased()
                if lower.contains("http://") || lower.contains("https://") || normalized.hasPrefix("/") || normalized.hasPrefix("~/") {
                    continue
                }

                let components = (match.addressComponents ?? [:]).filter {
                    !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                let normalizedRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
                let hasStreetCue = addressStreetCueRegex.firstMatch(in: normalized, range: normalizedRange) != nil
                let hasDigits = normalized.contains(where: \.isNumber)

                // Accept when NSDataDetector found >= 2 structured components (e.g. Street + City / City + State / City + ZIP),
                // OR a single high-signal street component with length >= 8 and street/digit cues.
                let isConfident: Bool
                if components.count >= 2 {
                    isConfident = true
                } else if components[.street] != nil && normalized.count >= 8 && (hasStreetCue || hasDigits) {
                    isConfident = true
                } else if normalized.count >= 10 && hasStreetCue && hasDigits {
                    isConfident = true
                } else {
                    isConfident = false
                }

                guard isConfident else { continue }
                if seen.insert(lower).inserted {
                    results.append((raw: rawSlice.trimmingCharacters(in: .whitespacesAndNewlines), normalizedAddress: normalized))
                    matchedRanges.append(match.range)
                }
            }
        }

        if results.count < maxCount {
            for match in chineseAddressCandidateRegex.matches(in: trimmed, options: [], range: fullRange) {
                guard results.count < maxCount,
                      match.range.location != NSNotFound,
                      match.range.location + match.range.length <= nsTrimmed.length
                else { continue }

                if matchedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    continue
                }

                let rawSlice = nsTrimmed.substring(with: match.range)
                var candidate = rawSlice
                    .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?。，；：！？")))

                for prefix in chineseAddressLeadingPrefixes {
                    if candidate.hasPrefix(prefix), candidate.count > prefix.count + 4 {
                        let stripped = String(candidate.dropFirst(prefix.count))
                        let strippedRange = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
                        if chineseAddressAdminLevel1Regex.firstMatch(in: stripped, range: strippedRange) != nil
                            || chineseAddressAdminCityRegex.firstMatch(in: stripped, range: strippedRange) != nil
                            || chineseAddressAdminDistrictRegex.firstMatch(in: stripped, range: strippedRange) != nil
                        {
                            candidate = stripped
                            break
                        }
                    }
                }

                guard candidate.count >= 6 else { continue }
                let lower = candidate.lowercased()
                if lower.contains("http://") || lower.contains("https://") || candidate.hasPrefix("/") || candidate.hasPrefix("~/") {
                    continue
                }

                let candidateRange = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
                let hasLevel1 = chineseAddressAdminLevel1Regex.firstMatch(in: candidate, range: candidateRange) != nil
                let hasCity = chineseAddressAdminCityRegex.firstMatch(in: candidate, range: candidateRange) != nil
                let hasDistrict = chineseAddressAdminDistrictRegex.firstMatch(in: candidate, range: candidateRange) != nil
                let adminLevelCount = (hasLevel1 ? 1 : 0) + (hasCity ? 1 : 0) + (hasDistrict ? 1 : 0)
                guard adminLevelCount >= 1 else { continue }

                let hasRoad = chineseAddressRoadRegex.firstMatch(in: candidate, range: candidateRange) != nil
                let hasBuildingOrNumber = chineseAddressBuildingOrNumberRegex.firstMatch(in: candidate, range: candidateRange) != nil

                let isConfident = (hasRoad && hasBuildingOrNumber) || (adminLevelCount >= 2 && hasBuildingOrNumber)
                guard isConfident else { continue }

                let overlapsExistingText = seen.contains(where: { $0.contains(lower) || lower.contains($0) })
                guard !overlapsExistingText else { continue }

                if seen.insert(lower).inserted {
                    results.append((raw: candidate, normalizedAddress: candidate))
                    matchedRanges.append(match.range)
                }
            }
        }

        return results
    }

    private static let embeddedMathRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./:@$€£¥₺₩₱฿₽₹₫₪-])(\(?\s*\d+(?:\.\d+)?\s*\)?(?:\s*(?:[+*\/×÷]|\s-\s)\s*\(?\s*\d+(?:\.\d+)?\s*\)?)+)(?![A-Za-z0-9_./:-])"#
    )

    /// Detects standalone or embedded arithmetic expressions in single- or multi-line text while avoiding
    /// dates, phone numbers, URLs, file paths, and timestamps.
    static func detectMathResults(
        in text: String,
        excludingRanges: [NSRange] = [],
        maxCount: Int = 3
    ) -> [(expression: String, formattedResult: String)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxCount > 0 else { return [] }

        if let standalone = evaluateSimpleMath(trimmed) {
            return [standalone]
        }

        let nsTrimmed = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsTrimmed.length)
        var results: [(expression: String, formattedResult: String)] = []
        var seen = Set<String>()

        for match in embeddedMathRegex.matches(in: trimmed, range: fullRange) {
            guard results.count < maxCount else { break }
            let exprRange = match.range(at: 1)
            if excludingRanges.contains(where: { NSIntersectionRange($0, exprRange).length > 0 }) {
                continue
            }
            guard exprRange.location != NSNotFound,
                  exprRange.location + exprRange.length <= nsTrimmed.length
            else { continue }
            let candidate = nsTrimmed.substring(with: exprRange).trimmingCharacters(in: .whitespacesAndNewlines)
            if let evaluated = evaluateSimpleMath(candidate),
               seen.insert(evaluated.expression).inserted
            {
                results.append(evaluated)
            }
        }

        return results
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

    // MARK: - P1 Offline Currency (FX), Unit Conversion, JWT, Cron, Unicode, Case & Redacted Copy

    struct CurrencyConversionResult: Equatable, Sendable {
        let raw: String
        let sourceCurrency: String
        let sourceAmount: Double
        let targetCurrency: String
        let convertedAmount: Double
        let convertedDisplay: String
        let references: [CurrencyReferenceConversion]

        init(
            raw: String,
            sourceCurrency: String,
            sourceAmount: Double,
            targetCurrency: String,
            convertedAmount: Double,
            convertedDisplay: String,
            references: [CurrencyReferenceConversion] = []
        ) {
            self.raw = raw
            self.sourceCurrency = sourceCurrency
            self.sourceAmount = sourceAmount
            self.targetCurrency = targetCurrency
            self.convertedAmount = convertedAmount
            self.convertedDisplay = convertedDisplay
            self.references = references
        }
    }

    struct UnitConversionResult: Equatable, Sendable {
        let raw: String
        let convertedDisplay: String
    }

    struct JWTDecodeResult: Equatable, Sendable {
        let summary: String
        let formattedJSON: String
        let expirationNote: String?
    }

    /// Reference CNY rates for zero-latency offline conversion (1 unit of currency → CNY),
    /// derived directly from `ExchangeRateStore.fallbackRates` covering all 35 FxPeek currencies + RMB.
    static let referenceCNYRates: [String: Double] = {
        let cnyPerUSD = ExchangeRateStore.fallbackRates["CNY"] ?? 7.24
        var map: [String: Double] = [:]
        for (code, perUSD) in ExchangeRateStore.fallbackRates where perUSD > 0 {
            map[code] = cnyPerUSD / perUSD
        }
        map["CNY"] = 1.0
        map["RMB"] = 1.0
        return map
    }()

    // MARK: - FxPeek-Aligned 35-Currency Multi-Price Parser (<1ms Sync)

    private static let euroDotThousandCodes: Set<String> = [
        "EUR", "PLN", "CZK", "HUF", "DKK", "SEK", "NOK",
        "IDR", "VND", "CLP", "BRL", "TRY",
    ]

    private static let fxNumCore = #"(?:\d{1,3}(?:,\d{3})+(?:\.\d{1,6})?|\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?|\d{1,3}(?:[\u00A0\u202F ]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,6})?)"#
    private static let fxNumPrefixBounded = #"(?<![\d.,])("# + fxNumCore + #")(?:([kK])(?![A-Za-z0-9_.]))?(?![\dA-Za-z]|[.,]\d)"#
    private static let fxNumSuffixBounded = #"(?<![$€£¥₩₺₱฿₽₹₫₪\d.,])("# + fxNumCore + #")(?:([kK])(?![A-Za-z0-9_.]))?(?![\d]|[.,]\d)"#

    private static let prefixedSymbolAlternation = [
        #"CLP\s*\$"#, #"US\s*\$"#, #"AU\s*\$"#, #"CA\s*\$"#, #"HK\s*\$"#,
        #"NT\s*\$"#, #"TW\s*\$"#, #"SG\s*\$"#, #"NZ\s*\$"#, #"MX\s*\$"#,
        #"CN\s*¥"#, #"JP\s*¥"#, #"E\s*£"#,
        #"A\$"#, #"C\$"#, #"S\$"#, #"R\$"#,
    ].joined(separator: "|")

    private static let fxPrefixedSymBeforeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])("# + prefixedSymbolAlternation + #")\s*"# + fxNumPrefixBounded
    )
    private static let fxPrefixedSymAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*(?<![A-Za-z])("# + prefixedSymbolAlternation + #")(?![A-Za-z\d])"#
    )

    private static let graphicSymbolMap: [String: String] = [
        "$": "USD",
        "€": "EUR",
        "£": "GBP",
        "¥": "YEN_AMBIGUOUS",
        "円": "JPY",
        "₩": "KRW",
        "₺": "TRY",
        "₱": "PHP",
        "฿": "THB",
        "₽": "RUB",
        "₹": "INR",
        "₫": "VND",
        "₪": "ILS",
    ]

    private static let fxGraphicBeforeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])([$€£¥₩₺₱฿₽₹₫₪])\s*"# + fxNumPrefixBounded
    )
    private static let fxGraphicAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*([$€£¥円₩₺₱฿₽₹₫₪])(?![A-Za-z\d])"#
    )

    private static let fxLetterSymBeforeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(RM|Rp\.?|zł|Kč|Ft|kr\.?|TL|R)(?![A-Za-z])\s*"# + fxNumPrefixBounded
    )
    private static let fxLetterSymAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*(?<![A-Za-z])(RM|zł|Kč|Ft|kr\.?|TL)(?![A-Za-z])"#
    )
    /// OCR misrecognition of Turkish Lira sign `₺` (U+20BA) as Japanese hiragana `も` (U+3082),
    /// e.g. `も7.499,99` or `も 120`. Strictly guarded against genuine Japanese sentences.
    private static let fxOCRMisreadTryBeforeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(も)\s*"# + fxNumPrefixBounded
    )
    private static let jpCounterAfterMoRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:円|個|人|回|日|月|年|つ|本|枚|件|歳|才|時|分|秒|倍|割|%|％|[\u3040-\u30FF])"#
    )

    /// Strict uppercase 3-letter ISO codes (all 35 FxPeek currencies + RMB alias). Case-sensitive to prevent
    /// false positives like `Try 14 days`, `rub 2`, `php 8.3`.
    private static let isoCodeAlternation: String = {
        var codes = ExchangeRateStore.allCurrencies.map(\.code)
        codes.append("RMB")
        return codes.sorted { $0.count > $1.count }.joined(separator: "|")
    }()

    private static let fxISOBeforeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])("# + isoCodeAlternation + #")(?![A-Za-z])\s*:?\s*"# + fxNumPrefixBounded
    )
    private static let fxISOAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*(?<![A-Za-z])("# + isoCodeAlternation + #")(?![A-Za-z])"#
    )

    private static let zhMultiCurrencyMap: [String: String] = {
        var map: [String: String] = [:]
        for cur in ExchangeRateStore.allCurrencies {
            if cur.name.count >= 2 {
                map[cur.name] = cur.code
            }
            for alias in cur.zhAliases where alias.count >= 2 && alias.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                map[alias] = cur.code
            }
        }
        return map
    }()

    private static let zhMultiAlternation: String = zhMultiCurrencyMap.keys
        .sorted { $0.count > $1.count }
        .map { NSRegularExpression.escapedPattern(for: $0) }
        .joined(separator: "|")

    private static let fxZHMultiBeforeRegex = try! NSRegularExpression(
        pattern: #"("# + zhMultiAlternation + #")\s*:?\s*"# + fxNumPrefixBounded
    )
    private static let fxZHMultiAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*("# + zhMultiAlternation + #")"#
    )

    private static let zhUnitPostfixMap: [String: String] = [
        "元": "CNY",
        "块": "CNY",
        "刀": "USD",
        "欧": "EUR",
        "镑": "GBP",
    ]
    private static let fxZHUnitAfterRegex = try! NSRegularExpression(
        pattern: fxNumSuffixBounded + #"\s*([元块刀欧镑])"#
    )
    private static let zhYuanBeforeBlockRegex = try! NSRegularExpression(
        pattern: #"(?:公元|西元|纪元|前)\s*$"#
    )
    private static let zhUnitNextBlock: [String: NSRegularExpression] = [
        "元": try! NSRegularExpression(pattern: #"^[旦年素宵帅首老气凶曲代史宝朝]"#),
        "块": try! NSRegularExpression(pattern: #"^[屏板砖头木肉地田肌石链硬电铁钢玻璃芯片卡状物]"#),
        "刀": try! NSRegularExpression(pattern: #"^[片锋刃口法客剑枪]"#),
        "欧": try! NSRegularExpression(pattern: #"^[洲美亚盟冠姆拉]"#),
        "镑": try! NSRegularExpression(pattern: #"^[重]"#),
    ]

    private static let phpVersionNumRegex = try! NSRegularExpression(pattern: #"^[1-9]\.\d$"#)
    private static let phpAfterGuardRegex = try! NSRegularExpression(pattern: #"^\s*(?:version|release|-fpm|-cli)"#, options: [.caseInsensitive])
    private static let tryAfterGuardRegex = try! NSRegularExpression(pattern: #"^\s*(?:days?|weeks?|months?|hours?|minutes?|times?|free|now|for)\b"#, options: [.caseInsensitive])
    private static let usCommaThousandsRegex = try! NSRegularExpression(pattern: #"^\d{1,3}(?:,\d{3})+$"#)
    private static let euroCommaDecimalRegex = try! NSRegularExpression(pattern: #"^\d+,\d{1,2}$"#)
    private static let euroMultiDotThousandsRegex = try! NSRegularExpression(pattern: #"^\d{1,3}(?:\.\d{3}){2,}$"#)
    private static let euroSingleDotThousandsRegex = try! NSRegularExpression(pattern: #"^[1-9]\d{0,2}\.\d{3}$"#)
    private static let standardDecimalRegex = try! NSRegularExpression(pattern: #"^\d+\.\d{1,6}$"#)
    private static let twoDecimalTailRegex = try! NSRegularExpression(pattern: #"[.,]\d{2}$"#)
    private static let explicitJPYMarkerRegex = try! NSRegularExpression(pattern: #"JP\s*¥|円|日元|日币|日圆|\bJPY\b"#)
    private static let explicitCNYMarkerRegex = try! NSRegularExpression(pattern: #"CN\s*¥|人民币|人名币|\bCNY\b|\bRMB\b"#)
    private static let jpContextWordsRegex = try! NSRegularExpression(pattern: #"(?:税込|税抜|送料|価格|本体|ポイント|カート|円|発売元|販売元|出荷元|日元|日币|日圆|\bJPY\b|JP\s*¥)"#)
    private static let cnContextWordsRegex = try! NSRegularExpression(pattern: #"(?:包邮|免运费|现价|售价|原价|券后|到手价|到手|人民币|人名币|满减|月销|折后|立减|特价|\bCNY\b|\bRMB\b|CN\s*¥)"#)

    /// 1:1 full-width to half-width currency symbol normalization preserving UTF-16 indices.
    static func normalizeFullWidthCurrencySymbols(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{FFE5}", with: "¥")
            .replacingOccurrences(of: "\u{FF04}", with: "$")
    }

    /// Localized number parser supporting US (`1,299.50`, `0.0015`), European (`1.299,50`, `19,99`, `1.299` for EUR etc.),
    /// and space/NBSP/narrow-NBSP thousands separators while rejecting malformed decimals (`1.2.3`).
    static func parseLocalizedNumber(_ numStr: String, currencyHint: String? = nil) -> Double? {
        let cleaned = numStr
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty,
              let first = cleaned.first, first.isASCII, first.isNumber,
              cleaned.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," })
        else { return nil }

        let hasDot = cleaned.contains(".")
        let hasComma = cleaned.contains(",")
        let cleanedRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)

        let canonical: String
        if hasDot && hasComma {
            guard let lastDot = cleaned.lastIndex(of: "."),
                  let lastComma = cleaned.lastIndex(of: ",")
            else { return nil }
            if lastComma > lastDot {
                // European: 1.299,50 -> 1299.50
                let parts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[1].count >= 1, parts[1].count <= 2 else { return nil }
                canonical = cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {
                // US/UK: 1,299.50 -> 1299.50
                let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[1].count >= 1, parts[1].count <= 6 else { return nil }
                canonical = cleaned.replacingOccurrences(of: ",", with: "")
            }
        } else if hasComma {
            if usCommaThousandsRegex.firstMatch(in: cleaned, range: cleanedRange) != nil {
                canonical = cleaned.replacingOccurrences(of: ",", with: "")
            } else if euroCommaDecimalRegex.firstMatch(in: cleaned, range: cleanedRange) != nil {
                canonical = cleaned.replacingOccurrences(of: ",", with: ".")
            } else {
                return nil
            }
        } else if hasDot {
            if euroMultiDotThousandsRegex.firstMatch(in: cleaned, range: cleanedRange) != nil {
                canonical = cleaned.replacingOccurrences(of: ".", with: "")
            } else if euroSingleDotThousandsRegex.firstMatch(in: cleaned, range: cleanedRange) != nil,
                      let hint = currencyHint,
                      euroDotThousandCodes.contains(hint)
            {
                canonical = cleaned.replacingOccurrences(of: ".", with: "")
            } else if standardDecimalRegex.firstMatch(in: cleaned, range: cleanedRange) != nil {
                canonical = cleaned
            } else {
                return nil
            }
        } else {
            canonical = cleaned
        }

        guard let val = Double(canonical), val.isFinite else { return nil }
        return val
    }

    /// Disambiguates bare `¥` between `JPY` and `CNY` using explicit markers, Japanese kana/words,
    /// Chinese shopping words, and numeric heuristics (decimal favors CNY; integer >= 1000 favors JPY).
    static func detectBareYenCurrency(
        matchedText: String,
        context: String,
        amount: Double,
        rawNumberString: String
    ) -> String {
        let normMatch = normalizeFullWidthCurrencySymbols(matchedText)
        let matchRange = NSRange(normMatch.startIndex..<normMatch.endIndex, in: normMatch)
        if explicitJPYMarkerRegex.firstMatch(in: normMatch, range: matchRange) != nil { return "JPY" }
        if explicitCNYMarkerRegex.firstMatch(in: normMatch, range: matchRange) != nil { return "CNY" }

        let combined = normalizeFullWidthCurrencySymbols(context + " " + matchedText)
        let combinedRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)

        let hasKana = combined.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }
        if hasKana || jpContextWordsRegex.firstMatch(in: combined, range: combinedRange) != nil {
            return "JPY"
        }
        if cnContextWordsRegex.firstMatch(in: combined, range: combinedRange) != nil {
            return "CNY"
        }

        // Decimal prices (e.g., ¥1000.00, ¥99.90) strongly favor CNY
        let cleanedNum = rawNumberString.trimmingCharacters(in: .whitespaces)
        if cleanedNum.contains(".")
            || (cleanedNum.contains(",")
                && euroCommaDecimalRegex.firstMatch(in: cleanedNum, range: NSRange(cleanedNum.startIndex..<cleanedNum.endIndex, in: cleanedNum)) != nil)
        {
            return "CNY"
        }

        // Integer >= 1000 without Chinese context favors JPY
        if amount >= 1000 && abs(amount - amount.rounded()) < 1e-9 {
            return "JPY"
        }
        return "CNY"
    }

    private static func resolvePrefixedSymbolCode(_ token: String) -> String? {
        let compact = token.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        switch compact {
        case "CLP$": return "CLP"
        case "US$": return "USD"
        case "AU$", "A$": return "AUD"
        case "CA$", "C$": return "CAD"
        case "HK$": return "HKD"
        case "NT$", "TW$": return "TWD"
        case "SG$", "S$": return "SGD"
        case "NZ$": return "NZD"
        case "MX$": return "MXN"
        case "R$": return "BRL"
        case "CN¥": return "CNY"
        case "JP¥": return "JPY"
        case "E£": return "EGP"
        default: return nil
        }
    }

    /// Extracts all non-overlapping currency prices in original text order (deduplicated, capped at `maxCount`).
    /// Runs purely synchronously (<1ms) against `rateStore`'s in-memory snapshot.
    static func detectCurrencyConversions(
        in text: String,
        maxCount: Int = 4,
        rateStore: ExchangeRateStore = .shared
    ) -> [CurrencyConversionResult] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2_000, maxCount > 0 else { return [] }

        let norm = normalizeFullWidthCurrencySymbols(trimmed)
        let nsNorm = norm as NSString
        let nsTrimmed = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsNorm.length)

        struct RawCandidate {
            let start: Int
            let end: Int
            let raw: String
            let code: String
            let amount: Double
            let priority: Int
        }

        var candidates: [RawCandidate] = []

        func pushCandidate(range: NSRange, code: String, numStr: String, hasK: Bool, priority: Int) {
            guard range.location != NSNotFound,
                  range.location + range.length <= nsTrimmed.length,
                  var amount = parseLocalizedNumber(numStr, currencyHint: code)
            else { return }
            if hasK { amount *= 1_000 }
            guard amount.isFinite, amount > 0, amount <= 1_000_000_000_000 else { return }
            let rawSlice = nsTrimmed.substring(with: range)
            candidates.append(
                RawCandidate(
                    start: range.location,
                    end: range.location + range.length,
                    raw: rawSlice,
                    code: code,
                    amount: amount,
                    priority: priority
                )
            )
        }

        // 1. Prefixed multi-char symbols (priority 5)
        for match in fxPrefixedSymBeforeRegex.matches(in: norm, range: fullRange) {
            let tok = nsNorm.substring(with: match.range(at: 1))
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            if let code = resolvePrefixedSymbolCode(tok) {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 5)
            }
        }
        for match in fxPrefixedSymAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let tok = nsNorm.substring(with: match.range(at: 3))
            if let code = resolvePrefixedSymbolCode(tok) {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 5)
            }
        }

        // 2. Single graphic currency symbols (priority 4)
        for match in fxGraphicBeforeRegex.matches(in: norm, range: fullRange) {
            let sym = nsNorm.substring(with: match.range(at: 1))
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            let whole = nsNorm.substring(with: match.range(at: 0))
            // Guard against shell positional args like `$1` / `$2` inside longer shell text
            if sym == "$", !hasK, !numStr.contains("."), !numStr.contains(","), numStr.count == 1, norm != whole {
                continue
            }
            guard let mapped = graphicSymbolMap[sym] else { continue }
            let isYen = mapped == "YEN_AMBIGUOUS"
            guard var parsedVal = parseLocalizedNumber(numStr, currencyHint: isYen ? "JPY" : mapped) else { continue }
            if hasK { parsedVal *= 1_000 }
            guard parsedVal > 0 else { continue }
            let code = isYen
                ? detectBareYenCurrency(matchedText: whole, context: trimmed, amount: parsedVal, rawNumberString: numStr)
                : mapped
            pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 4)
        }
        for match in fxGraphicAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let sym = nsNorm.substring(with: match.range(at: 3))
            let whole = nsNorm.substring(with: match.range(at: 0))
            guard let mapped = graphicSymbolMap[sym] else { continue }
            let isYen = mapped == "YEN_AMBIGUOUS"
            guard var parsedVal = parseLocalizedNumber(numStr, currencyHint: isYen ? "JPY" : mapped) else { continue }
            if hasK { parsedVal *= 1_000 }
            guard parsedVal > 0 else { continue }
            let code = isYen
                ? detectBareYenCurrency(matchedText: whole, context: trimmed, amount: parsedVal, rawNumberString: numStr)
                : mapped
            pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 4)
        }

        // 3. Letter / diacritic currency symbols (priority 4, strict case)
        for match in fxLetterSymBeforeRegex.matches(in: norm, range: fullRange) {
            let tok = nsNorm.substring(with: match.range(at: 1))
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            let code: String?
            switch tok {
            case "RM": code = "MYR"
            case "Rp", "Rp.": code = "IDR"
            case "zł": code = "PLN"
            case "Kč": code = "CZK"
            case "Ft": code = "HUF"
            case "kr", "kr.": code = "SEK"
            case "TL": code = "TRY"
            case "R":
                let numRange = NSRange(numStr.startIndex..<numStr.endIndex, in: numStr)
                code = (twoDecimalTailRegex.firstMatch(in: numStr, range: numRange) != nil) ? "ZAR" : nil
            default: code = nil
            }
            if let code {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 4)
            }
        }
        for match in fxLetterSymAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let tok = nsNorm.substring(with: match.range(at: 3))
            let code: String?
            switch tok {
            case "RM": code = "MYR"
            case "zł": code = "PLN"
            case "Kč": code = "CZK"
            case "Ft": code = "HUF"
            case "kr", "kr.": code = "SEK"
            case "TL": code = "TRY"
            default: code = nil
            }
            if let code {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 4)
            }
        }

        // 3b. OCR misread `も` → `TRY` (₺) with strict Japanese-sentence anti-false-positive guard (priority 3)
        for match in fxOCRMisreadTryBeforeRegex.matches(in: norm, range: fullRange) {
            let wholeRange = match.range(at: 0)
            let moRange = match.range(at: 1)
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            if isLikelyOCRMisreadLiraMo(
                in: nsNorm,
                wholeRange: wholeRange,
                moRange: moRange,
                numStr: numStr
            ) {
                pushCandidate(range: wholeRange, code: "TRY", numStr: numStr, hasK: hasK, priority: 3)
            }
        }

        // 4. Strict uppercase 3-letter ISO codes + RMB alias (priority 3)
        for match in fxISOBeforeRegex.matches(in: norm, range: fullRange) {
            let rawCode = nsNorm.substring(with: match.range(at: 1))
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            let code = rawCode == "RMB" ? "CNY" : rawCode
            let matchEnd = match.range(at: 0).location + match.range(at: 0).length
            let afterLen = min(24, nsNorm.length - matchEnd)
            let afterSlice = afterLen > 0 ? nsNorm.substring(with: NSRange(location: matchEnd, length: afterLen)) : ""
            let afterRange = NSRange(afterSlice.startIndex..<afterSlice.endIndex, in: afterSlice)
            let numRange = NSRange(numStr.startIndex..<numStr.endIndex, in: numStr)

            // Guard against `PHP 8.3` / `PHP 7.4` programming language versions
            if code == "PHP", !hasK,
               (phpVersionNumRegex.firstMatch(in: numStr, range: numRange) != nil
                || phpAfterGuardRegex.firstMatch(in: afterSlice, range: afterRange) != nil)
            {
                continue
            }
            // Guard against uppercase banners like `TRY 14 DAYS`
            if code == "TRY", tryAfterGuardRegex.firstMatch(in: afterSlice, range: afterRange) != nil {
                continue
            }
            pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 3)
        }
        for match in fxISOAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let rawCode = nsNorm.substring(with: match.range(at: 3))
            let code = rawCode == "RMB" ? "CNY" : rawCode
            pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 3)
        }

        // 5. Multi-character Chinese currency names (priority 3)
        for match in fxZHMultiBeforeRegex.matches(in: norm, range: fullRange) {
            let name = nsNorm.substring(with: match.range(at: 1))
            let numStr = nsNorm.substring(with: match.range(at: 2))
            let hasK = match.range(at: 3).location != NSNotFound
            if let code = zhMultiCurrencyMap[name] {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 3)
            }
        }
        for match in fxZHMultiAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let name = nsNorm.substring(with: match.range(at: 3))
            if let code = zhMultiCurrencyMap[name] {
                pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 3)
            }
        }

        // 6. Single-character Chinese postfix units (priority 2, strictly postfix with lexical exclusions)
        for match in fxZHUnitAfterRegex.matches(in: norm, range: fullRange) {
            let numStr = nsNorm.substring(with: match.range(at: 1))
            let hasK = match.range(at: 2).location != NSNotFound
            let unit = nsNorm.substring(with: match.range(at: 3))
            guard let code = zhUnitPostfixMap[unit] else { continue }

            let matchStart = match.range(at: 0).location
            let matchEnd = matchStart + match.range(at: 0).length
            let beforeStart = max(0, matchStart - 6)
            let beforeSlice = nsNorm.substring(with: NSRange(location: beforeStart, length: matchStart - beforeStart))
            let afterLen = min(4, nsNorm.length - matchEnd)
            let afterSlice = afterLen > 0 ? nsNorm.substring(with: NSRange(location: matchEnd, length: afterLen)) : ""

            if unit == "元" {
                let beforeRange = NSRange(beforeSlice.startIndex..<beforeSlice.endIndex, in: beforeSlice)
                if zhYuanBeforeBlockRegex.firstMatch(in: beforeSlice, range: beforeRange) != nil {
                    continue
                }
            }
            if let nextBlock = zhUnitNextBlock[unit] {
                let afterRange = NSRange(afterSlice.startIndex..<afterSlice.endIndex, in: afterSlice)
                if nextBlock.firstMatch(in: afterSlice, range: afterRange) != nil {
                    continue
                }
            }

            pushCandidate(range: match.range(at: 0), code: code, numStr: numStr, hasK: hasK, priority: 2)
        }

        guard !candidates.isEmpty else { return [] }

        // Sort & resolve overlapping matches (prefer left-most, longer span, higher priority)
        candidates.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            let aLen = a.end - a.start
            let bLen = b.end - b.start
            if aLen != bLen { return aLen > bLen }
            return a.priority > b.priority
        }

        var resolved: [RawCandidate] = []
        for cur in candidates {
            var overlapped = false
            for idx in resolved.indices {
                let prev = resolved[idx]
                if cur.start < prev.end && cur.end > prev.start {
                    let curLen = cur.end - cur.start
                    let prevLen = prev.end - prev.start
                    if (curLen > prevLen && cur.priority >= prev.priority)
                        || (curLen == prevLen && cur.priority > prev.priority)
                    {
                        resolved[idx] = cur
                    }
                    overlapped = true
                    break
                }
            }
            if !overlapped {
                resolved.append(cur)
            }
        }
        resolved.sort { $0.start < $1.start }

        var results: [CurrencyConversionResult] = []
        var seenKeys = Set<String>()
        for item in resolved {
            guard results.count < maxCount else { break }
            let dedupKey = "\(item.code):\(String(format: "%.6f", item.amount))"
            guard seenKeys.insert(dedupKey).inserted else { continue }

            let targetCode = item.code == "CNY" ? "USD" : "CNY"
            guard let converted = rateStore.convert(item.amount, from: item.code, to: targetCode) else { continue }
            let formatted = formatCurrencyWithSymbol(converted, code: targetCode)
            let references = buildReferenceConversions(
                amount: item.amount,
                sourceCurrency: item.code,
                targetCurrency: targetCode,
                rateStore: rateStore
            )

            results.append(
                CurrencyConversionResult(
                    raw: item.raw,
                    sourceCurrency: item.code,
                    sourceAmount: item.amount,
                    targetCurrency: targetCode,
                    convertedAmount: converted,
                    convertedDisplay: formatted,
                    references: references
                )
            )
        }
        return results
    }

    /// Guards OCR `も` → `TRY` (`₺`) correction against genuine Japanese sentences like `私も100円` or `これも500`.
    private static func isLikelyOCRMisreadLiraMo(
        in nsText: NSString,
        wholeRange: NSRange,
        moRange: NSRange,
        numStr: String
    ) -> Bool {
        let matchEnd = wholeRange.location + wholeRange.length
        let afterLen = min(8, nsText.length - matchEnd)
        let afterSlice = afterLen > 0 ? nsText.substring(with: NSRange(location: matchEnd, length: afterLen)) : ""
        let afterRange = NSRange(afterSlice.startIndex..<afterSlice.endIndex, in: afterSlice)

        // Never treat `も<num>円` or `も<num><Japanese counter/kana>` as Turkish Lira
        if jpCounterAfterMoRegex.firstMatch(in: afterSlice, range: afterRange) != nil {
            return false
        }

        // Inspect the containing line excluding the matched `も` character itself
        let lineRange = nsText.lineRange(for: wholeRange)
        let beforeLineLen = max(0, moRange.location - lineRange.location)
        let beforeInLine = beforeLineLen > 0
            ? nsText.substring(with: NSRange(location: lineRange.location, length: beforeLineLen))
            : ""
        let afterMoLoc = moRange.location + moRange.length
        let afterLineLen = max(0, (lineRange.location + lineRange.length) - afterMoLoc)
        let afterInLine = afterLineLen > 0
            ? nsText.substring(with: NSRange(location: afterMoLoc, length: afterLineLen))
            : ""
        let lineWithoutMo = beforeInLine + afterInLine

        // Any other Hiragana/Katakana or Japanese shopping/pricing words on the same line -> genuine Japanese context
        let hasOtherKana = lineWithoutMo.unicodeScalars.contains { scalar in
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }
        if hasOtherKana {
            return false
        }
        let lineRangeNS = NSRange(lineWithoutMo.startIndex..<lineWithoutMo.endIndex, in: lineWithoutMo)
        if jpContextWordsRegex.firstMatch(in: lineWithoutMo, range: lineRangeNS) != nil {
            return false
        }

        // Check if number uses European decimal/thousands formatting (e.g. `7.499,99` or `19,99` or `7.499`)
        let numRange = NSRange(numStr.startIndex..<numStr.endIndex, in: numStr)
        let hasEuroFormat: Bool = {
            if numStr.contains("."), numStr.contains(","),
               let lastDot = numStr.lastIndex(of: "."),
               let lastComma = numStr.lastIndex(of: ","),
               lastComma > lastDot
            {
                return true
            }
            if euroCommaDecimalRegex.firstMatch(in: numStr, range: numRange) != nil {
                return true
            }
            if euroSingleDotThousandsRegex.firstMatch(in: numStr, range: numRange) != nil
                || euroMultiDotThousandsRegex.firstMatch(in: numStr, range: numRange) != nil
            {
                return true
            }
            return false
        }()

        // If `も` is immediately attached to a preceding Han/CJK character without whitespace or punctuation
        // (e.g. `私も500`, `今日も1000`), reject unless the amount has an unmistakable European price format (`7.499,99`).
        if let prevScalar = beforeInLine.unicodeScalars.last {
            let isAttachedCJK = (0x4E00...0x9FFF).contains(prevScalar.value)
                || (0x3400...0x4DBF).contains(prevScalar.value)
                || (0x3040...0x30FF).contains(prevScalar.value)
            if isAttachedCJK && !hasEuroFormat {
                return false
            }
        }

        return true
    }

    private static let defaultReferenceCurrencies = ["CNY", "USD", "EUR"]

    private static func buildReferenceConversions(
        amount: Double,
        sourceCurrency: String,
        targetCurrency: String,
        rateStore: ExchangeRateStore
    ) -> [CurrencyReferenceConversion] {
        var refs: [CurrencyReferenceConversion] = []
        for code in defaultReferenceCurrencies where code != sourceCurrency && code != targetCurrency {
            guard let val = rateStore.convert(amount, from: sourceCurrency, to: code) else { continue }
            refs.append(
                CurrencyReferenceConversion(
                    currencyCode: code,
                    formattedDisplay: formatCurrencyWithSymbol(val, code: code)
                )
            )
        }
        return refs
    }

    private static func formatCurrencyWithSymbol(_ value: Double, code: String) -> String {
        let formattedAmount = formatCurrencyAmount(value)
        switch code {
        case "USD": return "$\(formattedAmount)"
        case "CNY", "RMB": return "¥\(formattedAmount)"
        case "EUR": return "€\(formattedAmount)"
        case "GBP": return "£\(formattedAmount)"
        case "TRY": return "₺\(formattedAmount)"
        default: return "\(formattedAmount) \(code)"
        }
    }

    static func detectCurrencyConversion(
        in text: String,
        rateStore: ExchangeRateStore = .shared
    ) -> CurrencyConversionResult? {
        detectCurrencyConversions(in: text, maxCount: 1, rateStore: rateStore).first
    }

    private static func formatCurrencyAmount(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = value >= 1000 ? 0 : 2
        formatter.maximumFractionDigits = value >= 1000 ? 1 : 2
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    private static let unitRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(-?[0-9]+(?:\.[0-9]+)?)\s*(°F|℉|°C|℃|fl\s*oz|inches|inch|lbs|lb|pounds|pound|ounces|oz|miles|mile|feet|ft|yards|yd|gallons|gallon|gal)(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )
    private static let standaloneMetricOrInchRegex = try! NSRegularExpression(
        pattern: #"^(-?[0-9]+(?:\.[0-9]+)?)\s*(in|cm|km|kg)$"#,
        options: [.caseInsensitive]
    )

    static func detectUnitConversion(in text: String) -> UnitConversionResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        func convert(raw: String, value: Double, unit: String) -> UnitConversionResult? {
            guard value.isFinite, abs(value) <= 1_000_000_000 else { return nil }
            let u = unit.lowercased().replacingOccurrences(of: " ", with: "")
            switch u {
            case "°f", "℉":
                let c = (value - 32.0) * 5.0 / 9.0
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatTemperature(c))°C")
            case "°c", "℃":
                let f = value * 9.0 / 5.0 + 32.0
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatTemperature(f))°F")
            case "in", "inch", "inches":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 2.54)) cm")
            case "ft", "feet":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 0.3048)) m")
            case "yd", "yards":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 0.9144)) m")
            case "mile", "miles":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 1.60934)) km")
            case "lb", "lbs", "pound", "pounds":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 0.453592)) kg")
            case "oz", "ounces":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 28.3495)) g")
            case "floz":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 29.5735)) mL")
            case "gal", "gallon", "gallons":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value * 3.78541)) L")
            case "cm":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value / 2.54)) in")
            case "km":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value / 1.60934)) mi")
            case "kg":
                guard value > 0 else { return nil }
                return UnitConversionResult(raw: raw, convertedDisplay: "\(formatCompactUnit(value / 0.453592)) lb")
            default:
                return nil
            }
        }

        if let match = unitRegex.firstMatch(in: trimmed, range: fullRange),
           let rawRange = Range(match.range(at: 0), in: trimmed),
           let numRange = Range(match.range(at: 1), in: trimmed),
           let unitRange = Range(match.range(at: 2), in: trimmed),
           let val = Double(trimmed[numRange])
        {
            return convert(raw: String(trimmed[rawRange]), value: val, unit: String(trimmed[unitRange]))
        }

        // Ambiguous short units (`in`, `cm`, `km`, `kg`) only convert when the entire selection is standalone
        if let match = standaloneMetricOrInchRegex.firstMatch(in: trimmed, range: fullRange),
           let numRange = Range(match.range(at: 1), in: trimmed),
           let unitRange = Range(match.range(at: 2), in: trimmed),
           let val = Double(trimmed[numRange])
        {
            return convert(raw: trimmed, value: val, unit: String(trimmed[unitRange]))
        }

        return nil
    }

    private static func formatTemperature(_ value: Double) -> String {
        let rawOneDec = (value * 10).rounded() / 10
        let oneDec = abs(rawOneDec) < 0.05 ? 0.0 : rawOneDec
        if oneDec == oneDec.rounded() {
            return String(format: "%.0f", oneDec)
        }
        return String(format: "%.1f", oneDec)
    }

    private static func formatCompactUnit(_ value: Double) -> String {
        let rawRounded = (value * 100).rounded() / 100
        let rounded = abs(rawRounded) < 0.005 ? 0.0 : rawRounded
        if rounded == rounded.rounded() {
            return String(format: "%.0f", rounded)
        }
        let oneDec = (value * 10).rounded() / 10
        if abs(rounded - oneDec) < 0.005 {
            return String(format: "%.1f", abs(oneDec) < 0.05 ? 0.0 : oneDec)
        }
        return String(format: "%.2f", rounded)
    }

    /// Decodes an unverified JWT (`header.payload.signature`) completely offline.
    static func decodeJWT(_ text: String) -> JWTDecodeResult? {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.lowercased().hasPrefix("bearer ") {
            candidate = String(candidate.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        guard candidate.count >= 24, candidate.count <= 8_192,
              !candidate.contains(" "), !candidate.contains("\n")
        else { return nil }

        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }

        func decodeBase64URLJSON(_ segment: Substring) -> [String: Any]? {
            var base64 = segment
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let rem = base64.count % 4
            if rem > 0 {
                base64.append(String(repeating: "=", count: 4 - rem))
            }
            guard let data = Data(base64Encoded: base64),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            return obj
        }

        guard let header = decodeBase64URLJSON(parts[0]),
              let payload = decodeBase64URLJSON(parts[1]),
              header["alg"] != nil || header["typ"] != nil
        else { return nil }

        let combined: [String: Any] = ["header": header, "payload": payload]
        guard let prettyData = try? JSONSerialization.data(
            withJSONObject: combined,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
              let prettyJSON = String(data: prettyData, encoding: .utf8)
        else { return nil }

        let alg = (header["alg"] as? String) ?? "JWT"
        var expNote: String?
        if let rawExp = payload["exp"], !(rawExp is Bool),
           let expNum = (rawExp as? Double) ?? (rawExp as? Int).map(Double.init),
           (1_000_000_000...4_102_444_800).contains(expNum)
        {
            let expDate = Date(timeIntervalSince1970: expNum)
            let compactTime = formatCompactBeijingTime(unixSeconds: expNum)
            expNote = expDate < Date()
                ? String(localized: "已过期 (\(compactTime))")
                : String(localized: "有效至 \(compactTime)")
        }

        let summary: String
        if let expNote {
            summary = "\(alg) · \(expNote)"
        } else if let sub = payload["sub"] as? String, !sub.isEmpty {
            summary = "\(alg) · sub: \(String(sub.prefix(18)))"
        } else {
            summary = "\(alg) · \(payload.count) 项声明"
        }

        return JWTDecodeResult(summary: summary, formattedJSON: prettyJSON, expirationNote: expNote)
    }

    /// Explains standard 5-field Cron expressions into concise Chinese (e.g. `0 9 * * 1-5` → `每周一至周五 09:00`).
    static func explainCron(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains("\n") else { return nil }
        // Require at least one cron metacharacter so plain 5-number sequences never false-trigger
        guard trimmed.contains("*") || trimmed.contains("/") || trimmed.contains("-") || trimmed.contains(",") else {
            return nil
        }

        let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 5 else { return nil }

        let allowedChars = CharacterSet(charactersIn: "0123456789*/,-")
        guard fields.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy { allowedChars.contains($0) } }) else {
            return nil
        }

        let (minF, hourF, domF, monthF, dowF) = (fields[0], fields[1], fields[2], fields[3], fields[4])

        func validInt(_ s: String, in range: ClosedRange<Int>) -> Int? {
            guard let v = Int(s), range.contains(v) else { return nil }
            return v
        }

        func isValidField(_ field: String, range: ClosedRange<Int>) -> Bool {
            let parts = field.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard !parts.isEmpty else { return false }
            for part in parts {
                guard !part.isEmpty else { return false }
                let stepParts = part.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard stepParts.count <= 2 else { return false }
                if stepParts.count == 2 {
                    guard let step = Int(stepParts[1]), step > 0, step <= range.upperBound else { return false }
                }
                let base = stepParts[0]
                if base == "*" { continue }
                let dashParts = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                if dashParts.count == 1 {
                    guard validInt(dashParts[0], in: range) != nil else { return false }
                } else if dashParts.count == 2 {
                    guard let a = validInt(dashParts[0], in: range),
                          let b = validInt(dashParts[1], in: range),
                          a <= b
                    else { return false }
                } else {
                    return false
                }
            }
            return true
        }

        guard isValidField(minF, range: 0...59),
              isValidField(hourF, range: 0...23),
              isValidField(domF, range: 1...31),
              isValidField(monthF, range: 1...12),
              isValidField(dowF, range: 0...7)
        else { return nil }

        func fmtTime(_ h: Int, _ m: Int) -> String {
            String(format: "%02d:%02d", h, m)
        }

        func weekdayLabel(_ raw: String) -> String {
            switch raw {
            case "1-5": return "每周一至周五"
            case "0,6", "6,0", "6,7", "6-7": return "每周末"
            case "0", "7": return "每周日"
            case "1": return "每周一"
            case "2": return "每周二"
            case "3": return "每周三"
            case "4": return "每周四"
            case "5": return "每周五"
            case "6": return "每周六"
            default: return "周(\(raw))"
            }
        }

        // Common crisp patterns first
        if minF == "*", hourF == "*", domF == "*", monthF == "*", dowF == "*" {
            return String(localized: "每分钟执行")
        }
        if minF.hasPrefix("*/"), let step = Int(minF.dropFirst(2)), hourF == "*", domF == "*", monthF == "*", dowF == "*" {
            return String(localized: "每 \(step) 分钟执行")
        }
        if let m = validInt(minF, in: 0...59), hourF == "*", domF == "*", monthF == "*", dowF == "*" {
            return m == 0 ? String(localized: "每小时整点") : String(localized: "每小时第 \(m) 分")
        }
        if let m = validInt(minF, in: 0...59), hourF.hasPrefix("*/"), let hStep = Int(hourF.dropFirst(2)),
           domF == "*", monthF == "*", dowF == "*"
        {
            return m == 0 ? String(localized: "每 \(hStep) 小时整点") : String(localized: "每 \(hStep) 小时第 \(m) 分")
        }
        if let m = validInt(minF, in: 0...59), let h = validInt(hourF, in: 0...23) {
            let t = fmtTime(h, m)
            if domF == "*", monthF == "*", dowF == "*" {
                return String(localized: "每天 \(t)")
            }
            if domF == "*", monthF == "*", dowF != "*" {
                return "\(weekdayLabel(dowF)) \(t)"
            }
            if domF != "*", monthF == "*", dowF == "*" {
                return String(localized: "每月 \(domF) 日 \(t)")
            }
            if domF != "*", monthF != "*", dowF == "*" {
                return String(localized: "每年 \(monthF) 月 \(domF) 日 \(t)")
            }
        }

        // General human summary for other valid 5-field crons
        var parts: [String] = []
        if monthF != "*" { parts.append("\(monthF)月") }
        if domF != "*" { parts.append("\(domF)日") }
        if dowF != "*" { parts.append(weekdayLabel(dowF)) }
        if hourF != "*" { parts.append("\(hourF)时") }
        if minF != "*" { parts.append("\(minF)分") }
        return parts.isEmpty ? String(localized: "每分钟执行") : parts.joined(separator: " ")
    }

    private static let unicodeEscapeRegex = try! NSRegularExpression(
        pattern: #"\\u\{([0-9A-Fa-f]{1,6})\}|\\u([0-9A-Fa-f]{4})"#
    )

    /// Decodes `\uXXXX` (including surrogate pairs) and `\u{XXXXX}` Unicode escapes into readable UTF-8.
    static func decodeUnicodeEscapes(_ text: String) -> String? {
        guard text.contains("\\u"), text.count <= 4_096 else { return nil }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = unicodeEscapeRegex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return nil }

        // First try JSON string decoding for proper UTF-16 surrogate pair handling on `\uXXXX`
        var result = ""
        var cursor = text.startIndex
        var idx = 0
        while idx < matches.count {
            let match = matches[idx]
            guard let wholeRange = Range(match.range(at: 0), in: text) else {
                idx += 1
                continue
            }
            result.append(contentsOf: text[cursor..<wholeRange.lowerBound])

            if match.range(at: 1).location != NSNotFound,
               let hexRange = Range(match.range(at: 1), in: text),
               let scalarVal = UInt32(text[hexRange], radix: 16),
               let scalar = UnicodeScalar(scalarVal)
            {
                result.unicodeScalars.append(scalar)
                cursor = wholeRange.upperBound
                idx += 1
            } else if match.range(at: 2).location != NSNotFound,
                      let hexRange = Range(match.range(at: 2), in: text),
                      let unit = UInt16(text[hexRange], radix: 16)
            {
                // Check UTF-16 surrogate pair when immediately followed by another `\uXXXX`
                if (0xD800...0xDBFF).contains(unit),
                   idx + 1 < matches.count,
                   let nextWhole = Range(matches[idx + 1].range(at: 0), in: text),
                   nextWhole.lowerBound == wholeRange.upperBound,
                   matches[idx + 1].range(at: 2).location != NSNotFound,
                   let nextHex = Range(matches[idx + 1].range(at: 2), in: text),
                   let lowUnit = UInt16(text[nextHex], radix: 16),
                   (0xDC00...0xDFFF).contains(lowUnit)
                {
                    let combined = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(lowUnit) - 0xDC00)
                    if let scalar = UnicodeScalar(combined) {
                        result.unicodeScalars.append(scalar)
                    }
                    cursor = nextWhole.upperBound
                    idx += 2
                } else if let scalar = UnicodeScalar(unit) {
                    result.unicodeScalars.append(scalar)
                    cursor = wholeRange.upperBound
                    idx += 1
                } else {
                    result.append(contentsOf: text[wholeRange])
                    cursor = wholeRange.upperBound
                    idx += 1
                }
            } else {
                result.append(contentsOf: text[wholeRange])
                cursor = wholeRange.upperBound
                idx += 1
            }
        }
        result.append(contentsOf: text[cursor..<text.endIndex])
        return result == text ? nil : result
    }

    private static let emailRedactRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+-])([A-Za-z0-9._%+-])([A-Za-z0-9._%+-]{0,63})(@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,24})(?![A-Za-z0-9.-])"#
    )
    private static let cnPhoneRedactRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z_])(1[3-9][0-9])([0-9]{4})([0-9]{4})(?![0-9A-Za-z_])"#
    )
    private static let redactedMarkerRegex = try! NSRegularExpression(
        pattern: #"\[REDACTED\]"#
    )

    /// Masks API keys, Bearer/Basic/Token headers, PEM blocks, credentialed URIs, JWTs (delegating to
    /// `SensitiveContentGuard.redactSensitiveSecrets`), plus email addresses and mainland China phone numbers.
    static func redactSensitiveText(_ text: String) -> (redacted: String, redactedCount: Int)? {
        guard !text.isEmpty, text.count <= 32_768 else { return nil }
        let beforeMarkerCount = redactedMarkerRegex.numberOfMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text)
        )
        var output = SensitiveContentGuard.redactSensitiveSecrets(in: text)
        var count = 0
        if output != text {
            let afterMarkerCount = redactedMarkerRegex.numberOfMatches(
                in: output,
                range: NSRange(output.startIndex..<output.endIndex, in: output)
            )
            count += max(1, afterMarkerCount - beforeMarkerCount)
        }

        let emailRange = NSRange(output.startIndex..<output.endIndex, in: output)
        let emailMatches = emailRedactRegex.numberOfMatches(in: output, range: emailRange)
        if emailMatches > 0 {
            count += emailMatches
            output = emailRedactRegex.stringByReplacingMatches(in: output, range: emailRange, withTemplate: "$1***$3")
        }

        let phoneRange = NSRange(output.startIndex..<output.endIndex, in: output)
        let phoneMatches = cnPhoneRedactRegex.numberOfMatches(in: output, range: phoneRange)
        if phoneMatches > 0 {
            count += phoneMatches
            output = cnPhoneRedactRegex.stringByReplacingMatches(in: output, range: phoneRange, withTemplate: "$1****$3")
        }

        guard count > 0, output != text else { return nil }
        return (output, count)
    }

    private static let singleIdentifierRegex = try! NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9_-]{2,63}$"#
    )

    /// Offers a single-click identifier naming conversion (`snake_case` / `kebab-case` ↔ `camelCase`)
    /// ONLY when the selection is a standalone code identifier.
    static func smartCaseConversion(_ text: String) -> (targetLabel: String, converted: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard singleIdentifierRegex.firstMatch(in: trimmed, range: range) != nil else { return nil }

        if trimmed.contains("_") || trimmed.contains("-") {
            let parts = trimmed.split(whereSeparator: { $0 == "_" || $0 == "-" }).map { String($0).lowercased() }
            guard parts.count >= 2 else { return nil }
            let camel = parts.enumerated().map { idx, part in
                idx == 0 ? part : part.prefix(1).uppercased() + part.dropFirst()
            }.joined()
            guard camel != trimmed else { return nil }
            return ("camelCase", camel)
        }

        // camelCase / PascalCase -> snake_case
        let hasLower = trimmed.contains(where: { $0.isLowercase })
        let hasInternalUpper = trimmed.dropFirst().contains(where: { $0.isUppercase })
        guard hasLower && hasInternalUpper else { return nil }

        var snake = ""
        let chars = Array(trimmed)
        for (i, ch) in chars.enumerated() {
            if ch.isUppercase {
                let prevIsLower = i > 0 && (chars[i - 1].isLowercase || chars[i - 1].isNumber)
                let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                if i > 0 && (prevIsLower || nextIsLower) {
                    snake.append("_")
                }
                snake.append(ch.lowercased())
            } else {
                snake.append(ch)
            }
        }
        guard snake != trimmed, snake.contains("_") else { return nil }
        return ("snake_case", snake)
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
    case explainELI5
    case explainKISS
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
        case .explainELI5: String(localized: "ELI5 解释（5岁听懂）")
        case .explainKISS: String(localized: "KISS 极简核心")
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
        case .explainELI5: String(localized: "用生活比喻讲懂，像给 5 岁小孩展示")
        case .explainKISS: String(localized: "剥离废话，一句话直击最核心本质")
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
        case .explainELI5: "face.smiling"
        case .explainKISS: "bolt"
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
        case .explainELI5:
            .explainWithStyle(.eli5)
        case .explainKISS:
            .explainWithStyle(.kiss)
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
    var enableFXAndUnit: Bool = true
    var enableDevTools: Bool = true
    var enableRedactedCopy: Bool = true
    var enableUnwrapLineBreaks: Bool = true
    var enableMarkdownLink: Bool = true
    var enableSmartMenuAdaptation: Bool = true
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
        enableFXAndUnit: Bool = true,
        enableDevTools: Bool = true,
        enableRedactedCopy: Bool = true,
        enableUnwrapLineBreaks: Bool = true,
        enableMarkdownLink: Bool = true,
        enableSmartMenuAdaptation: Bool = true,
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
        self.enableFXAndUnit = enableFXAndUnit
        self.enableDevTools = enableDevTools
        self.enableRedactedCopy = enableRedactedCopy
        self.enableUnwrapLineBreaks = enableUnwrapLineBreaks
        self.enableMarkdownLink = enableMarkdownLink
        self.enableSmartMenuAdaptation = enableSmartMenuAdaptation
        self.enabledBuiltInServices = enabledBuiltInServices
        self.customActions = customActions
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, showMoreOnPlainText, enableOpenURL, enableQRCode, enableCleanURL
        case enableURLCodec, enableFilePath, enableTimestamp, enableColor, enableMath
        case enableJSONAndBase64, enableFXAndUnit, enableDevTools, enableRedactedCopy
        case enableUnwrapLineBreaks, enableMarkdownLink, enableSmartMenuAdaptation
        case enabledBuiltInServices, customActions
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
        enableFXAndUnit = try c.decodeIfPresent(Bool.self, forKey: .enableFXAndUnit) ?? true
        enableDevTools = try c.decodeIfPresent(Bool.self, forKey: .enableDevTools) ?? true
        enableRedactedCopy = try c.decodeIfPresent(Bool.self, forKey: .enableRedactedCopy) ?? true
        enableUnwrapLineBreaks = try c.decodeIfPresent(Bool.self, forKey: .enableUnwrapLineBreaks) ?? true
        enableMarkdownLink = try c.decodeIfPresent(Bool.self, forKey: .enableMarkdownLink) ?? true
        enableSmartMenuAdaptation = try c.decodeIfPresent(Bool.self, forKey: .enableSmartMenuAdaptation) ?? true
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
    case copyText(value: String, toastMessage: String, isSensitive: Bool = false)
    case revealInFinder(path: String)
    case openInTerminal(path: String)
    case translateToLanguage(code: String, displayName: String)
    case explainWithStyle(SmartPromptStyle)
    case runCustomPrompt(title: String, instruction: String)
    case openTempEditor
    case openCodecWorkbench(initialMode: CodecWorkbenchMode?, isAutoDetected: Bool)
    case runSmartMode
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
    /// Hard cap on items shown in the non-scrolling "More ▾" menu so it always displays completely without visual bloat.
    static let maxMoreItems = 8

    /// Computes semantic `SmartTrailingOperation` values already directly exposed on the active
    /// trigger (radial wheel or capsule) so `moreItems` never duplicates visible trigger actions.
    static func excludedOperations(
        for visibleTriggerActions: Set<TriggerCapsuleAction>,
        defaultExplainLensID: String = BuiltInExplainLens.kiss.id
    ) -> Set<SmartTrailingOperation> {
        var excluded = Set<SmartTrailingOperation>()
        for action in visibleTriggerActions {
            switch action {
            case let .explainWithStyle(style):
                excluded.insert(.explainWithStyle(style))
            case .slot(.explain):
                if defaultExplainLensID == BuiltInExplainLens.kiss.id {
                    excluded.insert(.explainWithStyle(.kiss))
                } else if defaultExplainLensID == BuiltInExplainLens.eli5.id {
                    excluded.insert(.explainWithStyle(.eli5))
                }
            case .slot, .copyAndDismiss, .searchInBrowser:
                break
            }
        }
        return excluded
    }

    /// Resolves a previewable & actionable Smart Mode entry for right-click / long-press right-click,
    /// forcing `SmartIntentRouter` enabled so users always see what Smart Mode will execute for `text`.
    static func smartModeAction(
        for text: String,
        config: SmartIntentConfig = SmartIntentConfig(),
        frontmostBundleID: String? = nil
    ) -> SmartTrailingAction? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var forcedConfig = config
        forcedConfig.isEnabled = true

        let decision = SmartIntentRouter.route(
            text: trimmed,
            source: .selection,
            config: forcedConfig,
            frontmostBundleID: frontmostBundleID
        )

        let title: String
        let subtitle: String
        let iconSystemName: String

        switch (decision.recommendedSlot, decision.promptStyle) {
        case (.explain, .explainError):
            if SmartIntentRouter.looksLikeErrorOrStackTrace(trimmed) {
                title = String(localized: "智能 · 解释报错")
                subtitle = String(localized: "定位异常堆栈与报错原因")
                iconSystemName = "ladybug"
            } else {
                title = String(localized: "智能 · 解释代码")
                subtitle = String(localized: "拆解代码逻辑与结构")
                iconSystemName = "chevron.left.forwardslash.chevron.right"
            }
        case (.explain, .standard) where decision.reason == "selection_dev_identifier_explain":
            title = String(localized: "智能 · 解释代码")
            subtitle = String(localized: "解析开发符号与用法")
            iconSystemName = "chevron.left.forwardslash.chevron.right"
        case (.translate, .conciseDictionary):
            title = String(localized: "智能 · 词典释义")
            subtitle = String(localized: "音标词性与简明释义")
            iconSystemName = "character.book.closed"
        case (.explain, .keyPointsSummary):
            title = String(localized: "智能 · 要点总结")
            subtitle = String(localized: "提炼长文核心结论")
            iconSystemName = "list.bullet.rectangle"
        case (.translate, .standard):
            title = String(localized: "智能 · 智能翻译")
            subtitle = String(localized: "外语内容直接翻译")
            iconSystemName = "character.bubble"
        default:
            title = String(localized: "智能 · 智能解释")
            subtitle = String(localized: "按语境给出简明解读")
            iconSystemName = "sparkles"
        }

        return SmartTrailingAction(
            id: "smart-mode:\(decision.reason)",
            title: title,
            subtitle: subtitle,
            iconSystemName: iconSystemName,
            section: .context,
            operation: .runSmartMode
        )
    }

    static func resolve(
        for rawText: String,
        config: SmartCapsuleConfig = .default,
        visibleTriggerActions: Set<TriggerCapsuleAction> = [],
        defaultExplainLensID: String = BuiltInExplainLens.kiss.id
    ) -> SmartTrailingResolution {
        guard config.isEnabled else { return .empty }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let excludedOperations = excludedOperations(
            for: visibleTriggerActions,
            defaultExplainLensID: defaultExplainLensID
        )

        let urls = LocalMicroDataDetector.detectAllURLs(in: trimmed)
        let microItems = LocalMicroDataDetector.detect(in: trimmed)

        var primary: SmartTrailingAction?
        var contextBucket: [SmartTrailingAction] = []
        var customBucket: [SmartTrailingAction] = []
        var presetBucket: [SmartTrailingAction] = []
        var essentialUtilityBucket: [SmartTrailingAction] = []
        var extraUtilityBucket: [SmartTrailingAction] = []
        var seenMoreIDs = Set<String>()
        var seenMoreOperations = Set<SmartTrailingOperation>()

        func append(_ action: SmartTrailingAction, to bucket: inout [SmartTrailingAction]) {
            if excludedOperations.contains(action.operation) { return }
            if let primary, primary.id == action.id || primary.operation == action.operation { return }
            guard !seenMoreIDs.contains(action.id),
                  !seenMoreOperations.contains(action.operation)
            else { return }
            seenMoreIDs.insert(action.id)
            seenMoreOperations.insert(action.operation)
            bucket.append(action)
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
                append(
                    SmartTrailingAction(
                        id: "qr-code",
                        title: String(localized: "生成二维码"),
                        subtitle: host,
                        iconSystemName: "qrcode",
                        section: .context,
                        operation: .showQRCode(payload: firstURL.absoluteString, displaySubtitle: readableSub)
                    ),
                    to: &contextBucket
                )
            }

            if config.enableURLCodec {
                if let decoded = LocalMicroDataDetector.decodeChineseURL(firstURL.absoluteString) {
                    append(
                        SmartTrailingAction(
                            id: "decode-chinese-url",
                            title: String(localized: "转为中文可读 URL"),
                            subtitle: decoded,
                            iconSystemName: "character.textbox",
                            section: .context,
                            operation: .openCodecWorkbench(initialMode: .urlDecode, isAutoDetected: true)
                        ),
                        to: &contextBucket
                    )
                } else if let encoded = LocalMicroDataDetector.encodeURLText(trimmed), trimmed.contains(where: { !$0.isASCII }) {
                    append(
                        SmartTrailingAction(
                            id: "encode-url",
                            title: String(localized: "URL 百分号编码"),
                            subtitle: encoded,
                            iconSystemName: "percent",
                            section: .context,
                            operation: .openCodecWorkbench(initialMode: .urlEncode, isAutoDetected: true)
                        ),
                        to: &contextBucket
                    )
                }
            }

            if config.enableCleanURL, let cleaned = LocalMicroDataDetector.cleanTrackingURL(firstURL) {
                append(
                    SmartTrailingAction(
                        id: "clean-url",
                        title: String(localized: "净链复制（去 \(cleaned.removedCount) 项追踪）"),
                        subtitle: cleaned.cleaned,
                        iconSystemName: "sparkles",
                        section: .context,
                        operation: .copyText(value: cleaned.cleaned, toastMessage: String(localized: "已复制净化链接"))
                    ),
                    to: &contextBucket
                )
            }

            if urls.count > 1, config.enableOpenURL {
                append(
                    SmartTrailingAction(
                        id: "open-all-urls",
                        title: String(localized: "批量打开全部 \(urls.count) 个链接"),
                        subtitle: urls.compactMap(\.host).prefix(3).joined(separator: ", "),
                        iconSystemName: "square.stack.3d.up",
                        section: .context,
                        operation: .openMultipleURLs(urls)
                    ),
                    to: &contextBucket
                )
            }

            if config.enableMarkdownLink {
                let mdTitle = LocalMicroDataDetector.decodeChineseURL(host) ?? host
                let mdLink = "[\(mdTitle)](\(firstURL.absoluteString))"
                append(
                    SmartTrailingAction(
                        id: "copy-markdown-link",
                        title: String(localized: "复制为 Markdown 链接"),
                        subtitle: mdLink,
                        iconSystemName: "link.badge.plus",
                        section: .utilities,
                        operation: .copyText(value: mdLink, toastMessage: String(localized: "已复制 Markdown 链接"))
                    ),
                    to: &extraUtilityBucket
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
            append(
                SmartTrailingAction(
                    id: "copy-expanded-path",
                    title: String(localized: "复制完整路径"),
                    subtitle: expandedPath,
                    iconSystemName: "doc.on.doc",
                    section: .context,
                    operation: .copyText(value: expandedPath, toastMessage: String(localized: "已复制完整路径"))
                ),
                to: &contextBucket
            )
            append(
                SmartTrailingAction(
                    id: "open-in-terminal",
                    title: String(localized: "在终端打开目录"),
                    subtitle: (expandedPath as NSString).deletingLastPathComponent,
                    iconSystemName: "terminal",
                    section: .context,
                    operation: .openInTerminal(path: expandedPath)
                ),
                to: &contextBucket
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
            append(
                SmartTrailingAction(
                    id: "copy-rgb",
                    title: String(localized: "复制 RGB"),
                    subtitle: converted.rgb,
                    iconSystemName: "eyedropper",
                    section: .context,
                    operation: .copyText(value: converted.rgb, toastMessage: String(localized: "已复制 \(converted.rgb)"))
                ),
                to: &contextBucket
            )
            append(
                SmartTrailingAction(
                    id: "copy-hsl",
                    title: String(localized: "复制 HSL"),
                    subtitle: converted.hsl,
                    iconSystemName: "slider.horizontal.3",
                    section: .context,
                    operation: .copyText(value: converted.hsl, toastMessage: String(localized: "已复制 \(converted.hsl)"))
                ),
                to: &contextBucket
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
            append(
                SmartTrailingAction(
                    id: "copy-ts-iso",
                    title: String(localized: "复制 ISO 8601 (UTC)"),
                    subtitle: isoUTC,
                    iconSystemName: "globe",
                    section: .context,
                    operation: .copyText(value: isoUTC, toastMessage: String(localized: "已复制 ISO 时间"))
                ),
                to: &contextBucket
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
            append(
                SmartTrailingAction(
                    id: "copy-math-equation",
                    title: String(localized: "复制完整等式"),
                    subtitle: "\(math.expression) = \(math.formattedResult)",
                    iconSystemName: "function",
                    section: .context,
                    operation: .copyText(value: "\(math.expression) = \(math.formattedResult)", toastMessage: String(localized: "已复制等式"))
                ),
                to: &contextBucket
            )
        }

        // 6. P1 Currency / FX & Common Unit Conversion context
        if primary == nil, config.enableFXAndUnit {
            let fxList = LocalMicroDataDetector.detectCurrencyConversions(in: trimmed, maxCount: 4)
            if let fx = fxList.first {
                primary = SmartTrailingAction(
                    id: "copy-fx:\(fx.raw)",
                    title: "≈ \(fx.convertedDisplay)",
                    subtitle: "\(fx.raw) → \(fx.targetCurrency) 参考汇率",
                    iconSystemName: "yensign.circle",
                    operation: .copyText(value: fx.convertedDisplay, toastMessage: String(localized: "已复制 \(fx.convertedDisplay)"))
                )
                if fxList.count > 1 {
                    for extraFX in fxList.dropFirst() {
                        append(
                            SmartTrailingAction(
                                id: "copy-fx:\(extraFX.raw)",
                                title: "\(extraFX.raw) ≈ \(extraFX.convertedDisplay)",
                                subtitle: "\(extraFX.sourceCurrency) → \(extraFX.targetCurrency)",
                                iconSystemName: "yensign.circle",
                                section: .context,
                                operation: .copyText(
                                    value: extraFX.convertedDisplay,
                                    toastMessage: String(localized: "已复制 \(extraFX.convertedDisplay)")
                                )
                            ),
                            to: &contextBucket
                        )
                    }
                }
                append(
                    SmartTrailingAction(
                        id: "copy-fx-full",
                        title: String(localized: "复制完整换算"),
                        subtitle: "\(fx.raw) ≈ \(fx.convertedDisplay)",
                        iconSystemName: "arrow.left.arrow.right",
                        section: .context,
                        operation: .copyText(value: "\(fx.raw) ≈ \(fx.convertedDisplay)", toastMessage: String(localized: "已复制汇率换算"))
                    ),
                    to: &contextBucket
                )
            }
        }

        if primary == nil, config.enableFXAndUnit,
           let unit = LocalMicroDataDetector.detectUnitConversion(in: trimmed)
        {
            primary = SmartTrailingAction(
                id: "copy-unit:\(unit.raw)",
                title: "≈ \(unit.convertedDisplay)",
                subtitle: "\(unit.raw) → \(unit.convertedDisplay)",
                iconSystemName: "ruler",
                operation: .copyText(value: unit.convertedDisplay, toastMessage: String(localized: "已复制 \(unit.convertedDisplay)"))
            )
        }

        // 7. P1 Dev tools: JWT / Cron / Unicode escape / Percent-encoded Chinese / JSON / Base64
        // Decoding / formatting actions open the offline Codec Workbench (preview first, copy on demand)
        // instead of silently overwriting the system clipboard.
        if primary == nil, config.enableDevTools,
           let jwt = LocalMicroDataDetector.decodeJWT(trimmed)
        {
            primary = SmartTrailingAction(
                id: "decode-jwt",
                title: String(localized: "解析 JWT"),
                subtitle: jwt.summary,
                iconSystemName: "key.viewfinder",
                operation: .openCodecWorkbench(initialMode: .jwtDecode, isAutoDetected: true)
            )
        }

        if primary == nil, config.enableDevTools,
           let cronReadable = LocalMicroDataDetector.explainCron(trimmed)
        {
            primary = SmartTrailingAction(
                id: "explain-cron",
                title: cronReadable,
                subtitle: trimmed,
                iconSystemName: "calendar.badge.clock",
                operation: .copyText(value: cronReadable, toastMessage: String(localized: "已复制 Cron 说明"))
            )
        }

        if primary == nil, config.enableDevTools,
           let decodedUnicode = LocalMicroDataDetector.decodeUnicodeEscapes(trimmed)
        {
            primary = SmartTrailingAction(
                id: "decode-unicode",
                title: String(localized: "Unicode 解码"),
                subtitle: decodedUnicode,
                iconSystemName: "character.textbox",
                operation: .openCodecWorkbench(initialMode: .unicodeDecode, isAutoDetected: true)
            )
        }

        if primary == nil, config.enableURLCodec,
           let decoded = LocalMicroDataDetector.decodeChineseURL(trimmed)
        {
            primary = SmartTrailingAction(
                id: "decode-chinese-url",
                title: String(localized: "解码中文"),
                subtitle: decoded,
                iconSystemName: "character.textbox",
                operation: .openCodecWorkbench(initialMode: .urlDecode, isAutoDetected: true)
            )
        }

        if primary == nil, config.enableJSONAndBase64,
           LocalMicroDataDetector.formatPrettyJSON(trimmed) != nil
        {
            primary = SmartTrailingAction(
                id: "format-json",
                title: String(localized: "格式化 JSON"),
                subtitle: String(localized: "2 空格缩进 · 键排序"),
                iconSystemName: "curlybraces",
                operation: .openCodecWorkbench(initialMode: .jsonPretty, isAutoDetected: true)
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
                operation: .openCodecWorkbench(initialMode: .base64Decode, isAutoDetected: true)
            )
        }

        // 8. Universal "More ▾" utilities, built-in AI/translation presets & custom actions
        let shouldPopulateUniversalMore = (primary != nil) || config.showMoreOnPlainText
        if shouldPopulateUniversalMore {
            // 8a. User custom actions (prioritized cleanly so user-defined actions are never crowded out)
            for custom in config.customActions.prefix(SmartCapsuleConfig.maxCustomActions) where custom.isEnabled {
                let cleanTitle = custom.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanPayload = custom.payload.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTitle.isEmpty, !cleanPayload.isEmpty else { continue }
                switch custom.kind {
                case .openURL:
                    if let targetURL = custom.resolvedURL(for: trimmed) {
                        append(
                            SmartTrailingAction(
                                id: "custom:\(custom.id)",
                                title: cleanTitle,
                                subtitle: targetURL.host ?? cleanPayload,
                                iconSystemName: custom.iconSystemName,
                                section: .utilities,
                                operation: .openURL(targetURL)
                            ),
                            to: &customBucket
                        )
                    }
                case .aiPrompt:
                    append(
                        SmartTrailingAction(
                            id: "custom:\(custom.id)",
                            title: cleanTitle,
                            subtitle: String(cleanPayload.prefix(36)),
                            iconSystemName: custom.iconSystemName,
                            section: .aiAndTranslate,
                            operation: .runCustomPrompt(title: cleanTitle, instruction: cleanPayload)
                        ),
                        to: &customBucket
                    )
                }
            }

            // 8b. Built-in quick translation & AI writing presets (section: .aiAndTranslate)
            // When `enableSmartMenuAdaptation` is enabled, automatically filters redundant same-language
            // translation options and prioritizes the most relevant actions for the selected text.
            let enabledPresets = BuiltInSmartServicePreset.allCases.filter { config.isBuiltInServiceEnabled($0) }
            let adaptedPresets = config.enableSmartMenuAdaptation
                ? SmartMenuContextClassifier.adaptedPresets(enabledPresets, for: trimmed)
                : enabledPresets
            for preset in adaptedPresets {
                append(
                    SmartTrailingAction(
                        id: "preset:\(preset.rawValue)",
                        title: preset.title,
                        subtitle: nil,
                        iconSystemName: preset.iconSystemName,
                        section: .aiAndTranslate,
                        operation: preset.operation
                    ),
                    to: &presetBucket
                )
            }

            // 8c. High-signal contextual utilities (only shown when genuinely useful; zero bloat)
            var hasRedactedUtility = false
            if config.enableRedactedCopy,
               let redacted = LocalMicroDataDetector.redactSensitiveText(trimmed)
            {
                append(
                    SmartTrailingAction(
                        id: "redact-copy",
                        title: String(localized: "脱敏复制（隐藏 \(redacted.redactedCount) 处）"),
                        subtitle: String(redacted.redacted.prefix(36)),
                        iconSystemName: "eye.slash",
                        section: .utilities,
                        operation: .copyText(value: redacted.redacted, toastMessage: String(localized: "已脱敏复制"))
                    ),
                    to: &essentialUtilityBucket
                )
                hasRedactedUtility = true
            }

            append(
                SmartTrailingAction(
                    id: "open-temp-editor",
                    title: String(localized: "临时编辑"),
                    subtitle: String(localized: "标号 · 代码块 · 整理"),
                    iconSystemName: "square.and.pencil",
                    section: .utilities,
                    operation: .openTempEditor
                ),
                to: &essentialUtilityBucket
            )

            append(
                SmartTrailingAction(
                    id: "codec-workbench",
                    title: String(localized: "信息编解码"),
                    subtitle: String(localized: "URL · Base64 · JSON · JWT · GZIP"),
                    iconSystemName: "arrow.left.arrow.right.square",
                    section: .utilities,
                    operation: .openCodecWorkbench(initialMode: nil, isAutoDetected: false)
                ),
                to: &essentialUtilityBucket
            )

            if config.enableQRCode && trimmed.utf8.count <= 1_800 {
                let qrAction = SmartTrailingAction(
                    id: "qr-code",
                    title: String(localized: "生成二维码"),
                    subtitle: nil,
                    iconSystemName: "qrcode",
                    section: .utilities,
                    operation: .showQRCode(payload: trimmed, displaySubtitle: trimmed)
                )
                if hasRedactedUtility {
                    append(qrAction, to: &extraUtilityBucket)
                } else {
                    append(qrAction, to: &essentialUtilityBucket)
                }
            }

            if config.enableDevTools,
               let caseConv = LocalMicroDataDetector.smartCaseConversion(trimmed)
            {
                append(
                    SmartTrailingAction(
                        id: "smart-case",
                        title: String(localized: "转为 \(caseConv.targetLabel)"),
                        subtitle: caseConv.converted,
                        iconSystemName: "textformat.abc",
                        section: .utilities,
                        operation: .copyText(value: caseConv.converted, toastMessage: String(localized: "已复制 \(caseConv.converted)"))
                    ),
                    to: &extraUtilityBucket
                )
            }

            if config.enableUnwrapLineBreaks, trimmed.contains("\n") {
                let unwrapped = LocalMicroDataDetector.stripLineBreaksForCopy(trimmed)
                if unwrapped != trimmed {
                    append(
                        SmartTrailingAction(
                            id: "copy-unwrapped",
                            title: String(localized: "去换行纯文本复制"),
                            subtitle: nil,
                            iconSystemName: "text.alignleft",
                            section: .utilities,
                            operation: .copyText(value: unwrapped, toastMessage: String(localized: "已去换行复制"))
                        ),
                        to: &extraUtilityBucket
                    )
                }
            }

            if config.enableDevTools,
               let decodedUnicode = LocalMicroDataDetector.decodeUnicodeEscapes(trimmed)
            {
                append(
                    SmartTrailingAction(
                        id: "decode-unicode",
                        title: String(localized: "Unicode 解码"),
                        subtitle: String(decodedUnicode.prefix(36)),
                        iconSystemName: "character.textbox",
                        section: .utilities,
                        operation: .openCodecWorkbench(initialMode: .unicodeDecode, isAutoDetected: true)
                    ),
                    to: &extraUtilityBucket
                )
            }

            if config.enableURLCodec, urls.isEmpty,
               let decoded = LocalMicroDataDetector.decodeChineseURL(trimmed)
            {
                append(
                    SmartTrailingAction(
                        id: "decode-chinese-url",
                        title: String(localized: "URL 解码为中文"),
                        subtitle: String(decoded.prefix(36)),
                        iconSystemName: "character.textbox",
                        section: .utilities,
                        operation: .openCodecWorkbench(initialMode: .urlDecode, isAutoDetected: true)
                    ),
                    to: &extraUtilityBucket
                )
            }
        }

        // Priority-budgeted selection strictly capped at `maxMoreItems` (8) so the menu NEVER scrolls
        // and never overflows with low-value entries:
        // 1) Contextual items (up to 4)  2) User custom actions (up to 3)
        // 3) Essential utilities (redact-copy / qr-code, up to 2)
        // 4) Enabled built-in presets  5) Remaining extra utilities
        var chosen: [SmartTrailingAction] = []
        var chosenIDs = Set<String>()
        var chosenOperations = Set<SmartTrailingOperation>()
        func take(_ items: [SmartTrailingAction], maxTake: Int? = nil) {
            let remaining = Self.maxMoreItems - chosen.count
            guard remaining > 0 else { return }
            let cap = maxTake.map { min($0, remaining) } ?? remaining
            var added = 0
            for item in items {
                guard added < cap else { break }
                if excludedOperations.contains(item.operation) { continue }
                if let primary, primary.id == item.id || primary.operation == item.operation { continue }
                guard !chosenIDs.contains(item.id), !chosenOperations.contains(item.operation) else { continue }
                chosenIDs.insert(item.id)
                chosenOperations.insert(item.operation)
                chosen.append(item)
                added += 1
            }
        }

        take(contextBucket, maxTake: 4)
        take(customBucket, maxTake: SmartCapsuleConfig.maxCustomActions)
        take(essentialUtilityBucket, maxTake: 3)
        take(presetBucket)
        take(extraUtilityBucket)

        // Normalize ordering strictly by section (.context -> .aiAndTranslate -> .utilities)
        // so visual sections align 1:1 with keyboard shortcuts 1...8.
        let orderedMore = SmartMoreSection.allCases.flatMap { section in
            chosen.filter { $0.section == section }
        }

        return SmartTrailingResolution(primary: primary, moreItems: orderedMore)
    }
}

/// Pure, zero-latency (<0.2ms) local context classifier that adapts the "More ▾" built-in presets
/// to the selected text's language, length, and code/error shape so menus stay smart and clutter-free.
enum SmartMenuContextClassifier: Sendable {
    enum DominantLanguage: Equatable, Sendable {
        case chinese
        case english
        case japanese
        case mixedOrOther
    }

    struct Profile: Equatable, Sendable {
        let language: DominantLanguage
        let isCodeOrError: Bool
        let isLongText: Bool
        let isShortPhrase: Bool
    }

    static func analyze(_ text: String) -> Profile {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var hanCount = 0
        var kanaCount = 0
        var asciiLetterCount = 0
        var lineCount = 1

        for scalar in trimmed.unicodeScalars {
            if scalar == "\n" {
                lineCount += 1
            } else if (0x3040...0x30FF).contains(scalar.value) {
                kanaCount += 1
            } else if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                hanCount += 1
            } else if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                asciiLetterCount += 1
            }
        }

        let totalLetters = hanCount + kanaCount + asciiLetterCount
        let language: DominantLanguage
        if totalLetters == 0 {
            language = .mixedOrOther
        } else if kanaCount >= 2 && Double(kanaCount) / Double(totalLetters) >= 0.12 {
            language = .japanese
        } else if hanCount > 0 && Double(hanCount) / Double(totalLetters) >= 0.35 && Double(asciiLetterCount) / Double(totalLetters) < 0.45 {
            language = .chinese
        } else if asciiLetterCount >= 2 && hanCount == 0 && kanaCount == 0 {
            language = .english
        } else {
            language = .mixedOrOther
        }

        let isCodeOrError = looksLikeCodeOrError(trimmed)
        let charCount = trimmed.count
        let isLongText = charCount >= 80 || lineCount >= 3
        let isShortPhrase = charCount < 15 && lineCount == 1

        return Profile(
            language: language,
            isCodeOrError: isCodeOrError,
            isLongText: isLongText,
            isShortPhrase: isShortPhrase
        )
    }

    static func adaptedPresets(
        _ enabled: [BuiltInSmartServicePreset],
        for text: String
    ) -> [BuiltInSmartServicePreset] {
        guard !enabled.isEmpty else { return [] }
        let profile = analyze(text)

        // 1. Filter out clearly redundant presets for the current selection
        let filtered = enabled.filter { preset in
            switch preset {
            case .translateToChinese:
                return profile.language != .chinese
            case .translateToEnglish:
                return profile.language != .english
            case .translateToJapanese:
                return profile.language != .japanese
            case .summarizeBullets:
                return !profile.isShortPhrase
            case .fixGrammar, .polishProfessional, .explainELI5, .explainKISS, .explainCodeOrError:
                return true
            }
        }

        let candidates = filtered.isEmpty ? enabled : filtered

        // 2. Score and stably sort remaining presets so the highest-intent actions appear first
        func score(for preset: BuiltInSmartServicePreset) -> Int {
            var s = 0
            if profile.isCodeOrError {
                if preset == .explainCodeOrError { s += 50 }
                if preset == .polishProfessional { s -= 15 }
                if preset == .fixGrammar { s -= 10 }
            }
            if profile.isLongText {
                if preset == .summarizeBullets { s += 30 }
                if preset == .explainKISS { s += 20 }
            }
            switch profile.language {
            case .english, .japanese:
                if preset == .translateToChinese { s += 25 }
            case .chinese:
                if preset == .translateToEnglish { s += 25 }
            case .mixedOrOther:
                break
            }
            return s
        }

        return candidates.enumerated()
            .sorted { lhs, rhs in
                let ls = score(for: lhs.element)
                let rs = score(for: rhs.element)
                return ls == rs ? lhs.offset < rhs.offset : ls > rs
            }
            .map(\.element)
    }

    private static func looksLikeCodeOrError(_ text: String) -> Bool {
        let lower = text.lowercased()
        let errorMarkers = [
            "error:", "exception", "traceback", "stack trace", "panic:", "fatal:",
            "typeerror", "referenceerror", "syntaxerror", "nullpointerexception",
            "segfault", "segmentation fault", "exit code", "errno", "failed with",
        ]
        if errorMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        let strongCodeTokens = [
            "func ", "const ", "struct ", "async ", "await ",
            "curl ", "=>", "::", "```", "===", "!==", "-> ",
        ]
        if strongCodeTokens.contains(where: { lower.contains($0) }) {
            return true
        }
        if lower.contains("select ") && lower.contains(" from ") {
            return true
        }
        if (lower.hasPrefix("let ") || lower.hasPrefix("var ") || lower.contains("\nlet ") || lower.contains("\nvar "))
            && text.contains("=")
        {
            return true
        }
        if (lower.hasPrefix("import ") || lower.contains("\nimport "))
            && (text.contains(".") || text.contains(";") || lower.contains(" from ") || text.split(separator: " ").count == 2)
        {
            return true
        }
        let hasBraces = text.contains("{") && text.contains("}")
        let hasParensAndSemi = text.contains("(") && text.contains(")") && text.contains(";")
        return hasBraces || hasParensAndSemi
    }
}
