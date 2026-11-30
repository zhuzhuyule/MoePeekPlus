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

/// Validation errors returned when parsing an incoming lookup URL.
enum LookupURLParseError: Error, Equatable, Hashable, Sendable {
    case invalidURL
    case invalidScheme(String?)
    case invalidHost(String?)
    case invalidPath(String)
    case missingQuery
    case emptyQuery
    case queryTooLong(length: Int, maxLength: Int)
}

/// Pure, strict URL parser and builder for `moepeekplus://lookup?q=<text>&mode=<lookup|translate|explain|ask>`.
enum LookupURLRouter {
    static let scheme = "moepeekplus"
    static let host = "lookup"
    static let defaultMaxQueryLength = 4_000

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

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
        let effectiveMax = max(1, maxQueryLength)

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

        if rawQuery.count > effectiveMax {
            return .failure(.queryTooLong(length: rawQuery.count, maxLength: effectiveMax))
        }

        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return .failure(.emptyQuery)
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

        return .success(LookupRequest(query: trimmedQuery, mode: resolvedMode))
    }

    /// Convenience wrapper returning `nil` for invalid URLs.
    static func route(
        _ url: URL,
        maxQueryLength: Int = defaultMaxQueryLength
    ) -> LookupRequest? {
        guard case let .success(request) = parse(url, maxQueryLength: maxQueryLength) else {
            return nil
        }
        return request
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
        let effectiveMax = max(1, maxQueryLength)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= effectiveMax else {
            return nil
        }

        let encoded = percentEncodeQueryValue(trimmed)
        guard !encoded.isEmpty else { return nil }

        return URL(string: "\(scheme)://\(host)?q=\(encoded)&mode=\(mode.rawValue)")
    }
}
