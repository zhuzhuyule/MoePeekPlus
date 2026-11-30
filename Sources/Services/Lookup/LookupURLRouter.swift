import Foundation

/// Action mode requested via the `moepeekplus://lookup` URL scheme.
enum LookupMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case lookup
    case translate
    case explain
    case ask
}

/// Validated lookup payload parsed from `moepeekplus://lookup?q=<text>&mode=<mode>`.
struct LookupRequest: Equatable, Hashable, Sendable {
    let query: String
    let mode: LookupMode
}

/// Validation errors returned when parsing an incoming lookup or translate URL.
enum LookupURLParseError: Error, Equatable, Hashable, Sendable {
    case invalidURL
    case invalidScheme(String?)
    case invalidHost(String?)
    case invalidPath(String)
    case missingQuery
    case emptyQuery
    case queryTooLong(length: Int, maxLength: Int)
    case containsControlCharacters
}

/// Pure, strict URL parser and builder for:
/// - `moepeekplus://lookup?q=<text>&mode=<lookup|translate|explain|ask>`
/// - `moepeekplus://translate?text=<text>` (and legacy `mopeekplus://translate?text=<text>`)
enum LookupURLRouter {
    static let scheme = "moepeekplus"
    static let host = "lookup"
    static let translateHost = "translate"
    static let defaultMaxQueryLength = 4_000

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Returns `true` when `text` contains NUL (`\0`), C0 control characters (other than `\t`, `\n`, `\r`),
    /// DEL (`0x7F`), or C1 control scalars (`0x80...0x9F`).
    static func containsIllegalControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            if value == 0x09 || value == 0x0A || value == 0x0D {
                return false
            }
            return value <= 0x1F || value == 0x7F || (0x80...0x9F).contains(value)
        }
    }

    private static func validatePayload(
        _ raw: String,
        maxQueryLength: Int
    ) -> Result<String, LookupURLParseError> {
        let effectiveMax = max(1, maxQueryLength)
        if raw.count > effectiveMax {
            return .failure(.queryTooLong(length: raw.count, maxLength: effectiveMax))
        }
        if containsIllegalControlCharacters(raw) {
            return .failure(.containsControlCharacters)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.emptyQuery)
        }
        return .success(trimmed)
    }

    /// Parse and validate an incoming lookup URL string.
    static func parse(
        _ urlString: String,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> Result<LookupRequest, LookupURLParseError> {
        guard let url = URL(string: urlString) else {
            return .failure(.invalidURL)
        }
        return parse(url, maxQueryLength: maxQueryLength)
    }

    /// Parse and validate an incoming lookup `URL`.
    static func parse(
        _ url: URL,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> Result<LookupRequest, LookupURLParseError> {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.invalidURL)
        }

        guard let urlScheme = components.scheme?.lowercased(), urlScheme == scheme else {
            return .failure(.invalidScheme(components.scheme))
        }

        guard let urlHost = components.host?.lowercased(), urlHost == host else {
            return .failure(.invalidHost(components.host))
        }

        let path = components.path
        if !path.isEmpty && path != "/" {
            return .failure(.invalidPath(path))
        }

        let queryItems = components.queryItems ?? []
        guard let queryItem = queryItems.first(where: { $0.name == "q" }),
              let rawQuery = queryItem.value
        else {
            return .failure(.missingQuery)
        }

        let validatedQuery: String
        switch validatePayload(rawQuery, maxQueryLength: maxQueryLength) {
        case let .success(text):
            validatedQuery = text
        case let .failure(error):
            return .failure(error)
        }

        let resolvedMode: LookupMode
        if let rawMode = queryItems.first(where: { $0.name == "mode" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            let parsedMode = LookupMode(rawValue: rawMode)
        {
            resolvedMode = parsedMode
        } else {
            resolvedMode = .lookup
        }

        return .success(LookupRequest(query: validatedQuery, mode: resolvedMode))
    }

    /// Convenience wrapper returning `nil` for invalid lookup URLs.
    static func route(
        _ url: URL,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> LookupRequest? {
        guard case let .success(request) = parse(url, maxQueryLength: maxQueryLength) else {
            return nil
        }
        return request
    }

    /// Parse and validate an incoming translate URL string
    /// (`moepeekplus://translate?text=...` and legacy `mopeekplus://translate?text=...`).
    static func parseTranslate(
        _ urlString: String,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> Result<String, LookupURLParseError> {
        guard let url = URL(string: urlString) else {
            return .failure(.invalidURL)
        }
        return parseTranslate(url, maxQueryLength: maxQueryLength)
    }

    /// Parse and validate an incoming translate `URL` aligned with `lookup` security rules.
    static func parseTranslate(
        _ url: URL,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> Result<String, LookupURLParseError> {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.invalidURL)
        }

        guard let urlScheme = components.scheme?.lowercased(),
              AppIdentity.supportedURLSchemes.contains(urlScheme)
        else {
            return .failure(.invalidScheme(components.scheme))
        }

        guard let urlHost = components.host?.lowercased(), urlHost == translateHost else {
            return .failure(.invalidHost(components.host))
        }

        let path = components.path
        if !path.isEmpty && path != "/" {
            return .failure(.invalidPath(path))
        }

        let queryItems = components.queryItems ?? []
        guard let textItem = queryItems.first(where: { $0.name == "text" }),
              let rawText = textItem.value
        else {
            return .failure(.missingQuery)
        }

        return validatePayload(rawText, maxQueryLength: maxQueryLength)
    }

    /// Convenience wrapper returning `nil` for invalid translate URLs.
    static func routeTranslate(
        _ url: URL,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> String? {
        guard case let .success(text) = parseTranslate(url, maxQueryLength: maxQueryLength) else {
            return nil
        }
        return text
    }

    /// Strict RFC 3986 percent-encoding for URL query values.
    static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? ""
    }

    /// Symmetrically construct a `moepeekplus://lookup?q=<encoded>&mode=<mode>` URL.
    static func makeURL(
        query: String,
        mode: LookupMode = .lookup,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> URL? {
        guard case let .success(trimmed) = validatePayload(query, maxQueryLength: maxQueryLength) else {
            return nil
        }

        let encoded = percentEncodeQueryValue(trimmed)
        guard !encoded.isEmpty else { return nil }

        return URL(string: "\(scheme)://\(host)?q=\(encoded)&mode=\(mode.rawValue)")
    }
}
