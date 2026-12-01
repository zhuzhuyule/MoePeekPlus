import Foundation

/// Normalizes user-supplied API base URLs without restricting protocol to HTTPS or limiting hosts,
/// and formats network connection errors with target `host[:port]` context.
enum ProviderEndpointURL {
    /// Normalizes a user-entered Base URL:
    /// - trims leading/trailing whitespace and newlines
    /// - strips trailing slashes
    /// - supports `http://` and `https://` case-insensitively
    /// - auto-prepends `http://` when no scheme (`://`) is specified
    /// - validates that `URLComponents` resolves a non-empty `host`
    static func normalizeBaseURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            var rest = String(trimmed[schemeRange.upperBound...])
            while rest.hasSuffix("/") {
                rest.removeLast()
            }
            guard !rest.isEmpty else { return nil }
            candidate = "\(scheme)://\(rest)"
        } else {
            var withoutTrailingSlashes = trimmed
            while withoutTrailingSlashes.hasSuffix("/") {
                withoutTrailingSlashes.removeLast()
            }
            guard !withoutTrailingSlashes.isEmpty else { return nil }
            let lower = withoutTrailingSlashes.lowercased()
            if lower == "http:" || lower == "https:" {
                return nil
            }
            candidate = "http://\(withoutTrailingSlashes)"
        }

        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              let url = components.url
        else {
            return nil
        }

        var normalized = url.absoluteString
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Normalizes `base` and appends `path` (e.g. `"/chat/completions"`).
    static func endpointURL(base: String, path: String) -> URL? {
        guard let normalizedBase = normalizeBaseURL(base) else { return nil }
        let normalizedPath: String
        if path.isEmpty {
            normalizedPath = ""
        } else if path.hasPrefix("/") {
            normalizedPath = path
        } else {
            normalizedPath = "/\(path)"
        }
        return URL(string: "\(normalizedBase)\(normalizedPath)")
    }

    /// Trims outer ASCII whitespace (` `, `\t`, `\r`, `\n`) from an API key and rejects
    /// empty values or any remaining control character (`\0`, `\u{000B}`, embedded `\r`/`\n`, `\u{007F}`, etc.).
    static func normalizedAPIKey(_ raw: String) -> String? {
        let outerTrimSet = CharacterSet(charactersIn: " \t\r\n")
        let trimmed = raw.trimmingCharacters(in: outerTrimSet)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        return trimmed
    }

    /// Returns `host:port` when an explicit port is present, otherwise `host`.
    static func hostPortDescription(for url: URL) -> String {
        guard let host = url.host, !host.isEmpty else {
            return url.absoluteString
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    /// Formats a connection error with target `host[:port]` and a concise reason.
    static func formatConnectionError(_ error: Error, targetURL: URL) -> String {
        let target = hostPortDescription(for: targetURL)
        guard let urlError = error as? URLError else {
            return "\(target): \(error.localizedDescription)"
        }

        switch urlError.code {
        case .cannotConnectToHost:
            return String(localized: "Unable to connect to \(target) (connection refused or service not running)")
        case .timedOut:
            return String(localized: "Connection to \(target) timed out")
        case .cannotFindHost, .dnsLookupFailed:
            return String(localized: "Cannot resolve host \(target)")
        case .networkConnectionLost:
            return String(localized: "Connection to \(target) was interrupted")
        case .notConnectedToInternet:
            return String(localized: "No network connection (target: \(target))")
        case .appTransportSecurityRequiresSecureConnection:
            return String(localized: "Blocked HTTP connection to \(target)")
        default:
            return "\(target): \(urlError.localizedDescription)"
        }
    }

    /// Extracts and lowercases the host from a normalized endpoint URL, stripping IPv6 brackets if present.
    static func normalizedHost(_ raw: String) -> String? {
        guard let normalized = normalizeBaseURL(raw),
              let rawHost = URLComponents(string: normalized)?.host?.lowercased(),
              !rawHost.isEmpty
        else { return nil }

        if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") && rawHost.count > 2 {
            return String(rawHost.dropFirst().dropLast())
        }
        return rawHost
    }

    /// Strictly returns `true` only for local loopback hosts (`localhost`, `127.0.0.1`, `::1`).
    /// `0.0.0.0`, LAN RFC1918, Tailscale CGNAT (`100.64.0.0/10`), and `.local` explicitly return `false`.
    static func isLoopbackHost(_ raw: String) -> Bool {
        guard let host = normalizedHost(raw) else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Returns `true` when the URL targets a non-loopback private/LAN/Tailscale/`.local` endpoint
    /// or known self-hosted gateways (`gw.ause.cc`, `llm.ause.cc`).
    static func isSelfHostedOrPrivateEndpoint(_ raw: String) -> Bool {
        guard let host = normalizedHost(raw) else { return false }
        if isLoopbackHost(raw) {
            return false
        }
        return host == "gw.ause.cc" || host == "llm.ause.cc" || isLocalOrPrivateNetwork(raw)
    }

    /// Returns true if the URL targets localhost, loopback, `.local`, RFC1918 LAN, or Tailscale CGNAT (`100.64.0.0/10`).
    static func isLocalOrPrivateNetwork(_ raw: String) -> Bool {
        guard let host = normalizedHost(raw) else { return false }

        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" || host.hasSuffix(".local") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            if octets[0] == 10 || octets[0] == 127 { return true }
            if octets[0] == 192 && octets[1] == 168 { return true }
            if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
            if octets[0] == 100 && (64...127).contains(octets[1]) { return true }
        }
        return false
    }
}
