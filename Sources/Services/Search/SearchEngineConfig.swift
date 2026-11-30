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
}

/// Result of validating a search engine URL template.
enum SearchTemplateValidationResult: Equatable, Hashable, Sendable {
    case valid
    case invalid(SearchTemplateValidationError)

    var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

/// Search engine configuration supporting built-in presets and strictly validated
/// `http`/`https` custom URL templates containing `%s`.
struct SearchEngineConfig: Codable, Equatable, Hashable, Sendable {
    static let placeholder = "%s"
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

    /// Validate a URL template against the strict `http`/`https` allowlist, host requirement,
    /// `%s` placeholder presence, and authority-injection guard.
    static func validateTemplate(_ template: String) -> SearchTemplateValidationResult {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(.emptyTemplate)
        }

        if trimmed.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) {
            return .invalid(.containsControlOrWhitespace)
        }

        guard trimmed.contains(placeholder) else {
            return .invalid(.missingPlaceholder)
        }

        let probeString = trimmed.replacingOccurrences(of: placeholder, with: sentinel)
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

        let probeString = trimmedTemplate.replacingOccurrences(of: placeholder, with: sentinel)
        guard let expectedHost = URLComponents(string: probeString)?.host?.lowercased() else {
            return nil
        }

        let finalString = trimmedTemplate.replacingOccurrences(of: placeholder, with: encodedQuery)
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
}
