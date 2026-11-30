import Defaults
import Foundation

/// Built-in web search engine presets.
enum SearchEnginePreset: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case google
    case bing
    case duckDuckGo
    case baidu

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: "Google"
        case .bing: "Bing"
        case .duckDuckGo: "DuckDuckGo"
        case .baidu: "百度"
        }
    }

    var urlTemplate: String {
        switch self {
        case .google: "https://www.google.com/search?q=%s"
        case .bing: "https://www.bing.com/search?q=%s"
        case .duckDuckGo: "https://duckduckgo.com/?q=%s"
        case .baidu: "https://www.baidu.com/s?wd=%s"
        }
    }
}

/// Active search engine selection kind (preset or custom template).
enum SearchEngineKind: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case google
    case bing
    case duckDuckGo
    case baidu
    case custom

    var id: String { rawValue }

    var preset: SearchEnginePreset? {
        switch self {
        case .google: .google
        case .bing: .bing
        case .duckDuckGo: .duckDuckGo
        case .baidu: .baidu
        case .custom: nil
        }
    }

    var displayName: String {
        switch self {
        case .custom: "自定义"
        default: preset?.displayName ?? rawValue
        }
    }
}

/// Validation failure reason for a search engine URL template.
enum SearchTemplateValidationError: Error, Equatable, Hashable, Sendable {
    case emptyTemplate
    case containsControlOrWhitespace
    case missingPlaceholder
    case invalidURL
    case unsupportedScheme(String?)
    case missingHost
    case placeholderInAuthority

    /// User-facing Chinese validation error message for inline Settings feedback.
    var errorMessage: String {
        switch self {
        case .emptyTemplate:
            return "请输入自定义搜索 URL 模板，需包含 %s 或 {query} 占位符。"
        case .containsControlOrWhitespace:
            return "模板不能包含空格、换行或控制字符。"
        case .missingPlaceholder:
            return "模板必须包含 %s（或兼容别名 {query}）查询占位符。"
        case .invalidURL:
            return "URL 格式无效，请输入完整的 http:// 或 https:// 地址。"
        case let .unsupportedScheme(scheme):
            let label = scheme.map { "\($0):" } ?? "空协议"
            return "仅支持 http:// 或 https:// 协议，已拒绝不安全协议（\(label)）。"
        case .missingHost:
            return "URL 缺少有效域名或主机地址。"
        case .placeholderInAuthority:
            return "占位符只能放在路径或查询参数中，不能用于域名或认证字段。"
        }
    }
}

/// Result of validating a search engine URL template.
enum SearchTemplateValidationResult: Equatable, Hashable, Sendable {
    case valid
    case invalid(SearchTemplateValidationError)

    var isValid: Bool {
        if case .valid = self { return true }
        return false
    }

    var errorMessage: String? {
        if case let .invalid(error) = self {
            return error.errorMessage
        }
        return nil
    }
}

/// Search engine configuration supporting built-in presets and strictly validated
/// `http`/`https` custom URL templates containing `%s` (primary) or `{query}` (alias).
struct SearchEngineConfig: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let placeholder = "%s"
    static let queryPlaceholderAlias = "{query}"
    static let supportedPlaceholders: [String] = [placeholder, queryPlaceholderAlias]
    static let `default` = SearchEngineConfig(kind: .google, customTemplate: "")

    private static let allowedSchemes: Set<String> = ["http", "https"]
    private static let sentinel = "MOEPEEKSEARCHPLACEHOLDER"
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    var kind: SearchEngineKind
    var customTemplate: String

    init(kind: SearchEngineKind = .google, customTemplate: String = "") {
        self.kind = kind
        self.customTemplate = customTemplate
    }

    static func preset(_ preset: SearchEnginePreset) -> SearchEngineConfig {
        let kind: SearchEngineKind = switch preset {
        case .google: .google
        case .bing: .bing
        case .duckDuckGo: .duckDuckGo
        case .baidu: .baidu
        }
        return SearchEngineConfig(kind: kind, customTemplate: "")
    }

    static func custom(_ template: String) -> SearchEngineConfig {
        SearchEngineConfig(kind: .custom, customTemplate: template)
    }

    /// Active URL template for the currently selected search engine.
    var activeTemplate: String {
        if let preset = kind.preset {
            return preset.urlTemplate
        }
        return customTemplate
    }

    /// Replace all supported placeholders (`%s` and `{query}`) with `replacement`.
    private static func replacingPlaceholders(in template: String, with replacement: String) -> String {
        template
            .replacingOccurrences(of: placeholder, with: replacement)
            .replacingOccurrences(of: queryPlaceholderAlias, with: replacement)
    }

    private static func containsSupportedPlaceholder(_ template: String) -> Bool {
        template.contains(placeholder) || template.contains(queryPlaceholderAlias)
    }

    /// Rejects URL percent-encoded ASCII control characters (including `%00`, `%0a`, `%0d`, C0 `0x00...0x1F`, and DEL `0x7F`).
    private static func containsPercentEncodedControlCharacter(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 3 else { return false }
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == UInt8(ascii: "%"),
               let high = hexNibble(bytes[index + 1]),
               let low = hexNibble(bytes[index + 2])
            {
                let value = (high << 4) | low
                if value <= 0x1F || value == 0x7F {
                    return true
                }
                index += 3
                continue
            }
            index += 1
        }
        return false
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return byte - UInt8(ascii: "A") + 10
        default:
            return nil
        }
    }

    /// Validate a URL template against the strict `http`/`https` allowlist, host requirement,
    /// `%s` or `{query}` placeholder presence, and authority-injection guard.
    static func validateTemplate(_ template: String) -> SearchTemplateValidationResult {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(.emptyTemplate)
        }

        if trimmed.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) || containsPercentEncodedControlCharacter(trimmed) {
            return .invalid(.containsControlOrWhitespace)
        }

        guard containsSupportedPlaceholder(trimmed) else {
            return .invalid(.missingPlaceholder)
        }

        let probeString = replacingPlaceholders(in: trimmed, with: sentinel)
        guard let components = URLComponents(string: probeString), components.url != nil else {
            return .invalid(.invalidURL)
        }

        guard let scheme = components.scheme?.lowercased(), allowedSchemes.contains(scheme) else {
            return .invalid(.unsupportedScheme(components.scheme))
        }

        guard let host = components.host, !host.isEmpty else {
            return .invalid(.missingHost)
        }

        if host.localizedCaseInsensitiveContains(sentinel)
            || (components.user?.localizedCaseInsensitiveContains(sentinel) ?? false)
            || (components.password?.localizedCaseInsensitiveContains(sentinel) ?? false)
        {
            return .invalid(.placeholderInAuthority)
        }

        return .valid
    }

    static func isValidTemplate(_ template: String) -> Bool {
        validateTemplate(template).isValid
    }

    /// Strict RFC 3986 percent-encoding for a query parameter value so spaces, UTF-8,
    /// Emoji, and query delimiters (`&`, `=`, `+`, `#`, `?`, `%`) cannot inject parameters.
    static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? ""
    }

    /// Build a safe `http`/`https` search URL from a template and query string.
    static func buildSearchURL(template: String, query: String) -> URL? {
        let trimmedTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateTemplate(trimmedTemplate).isValid else { return nil }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return nil }

        let encodedQuery = percentEncodeQueryValue(trimmedQuery)
        guard !encodedQuery.isEmpty else { return nil }

        let probeString = replacingPlaceholders(in: trimmedTemplate, with: sentinel)
        guard let expectedHost = URLComponents(string: probeString)?.host?.lowercased() else {
            return nil
        }

        let finalString = replacingPlaceholders(in: trimmedTemplate, with: encodedQuery)
        guard let finalURL = URL(string: finalString),
              let finalComponents = URLComponents(url: finalURL, resolvingAgainstBaseURL: false),
              let finalScheme = finalComponents.scheme?.lowercased(),
              allowedSchemes.contains(finalScheme),
              let finalHost = finalComponents.host?.lowercased(),
              finalHost == expectedHost
        else {
            return nil
        }

        return finalURL
    }

    /// Build a search URL using the active engine configuration.
    func searchURL(for query: String) -> URL? {
        Self.buildSearchURL(template: activeTemplate, query: query)
    }

    /// Attempt to apply a custom template. When invalid, leaves `self` untouched so the
    /// previously persisted valid configuration is never overwritten.
    @discardableResult
    mutating func applyCustomTemplate(_ candidate: String) -> SearchTemplateValidationResult {
        let result = Self.validateTemplate(candidate)
        guard result.isValid else { return result }
        kind = .custom
        customTemplate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        return .valid
    }
}
