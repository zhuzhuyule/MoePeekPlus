import Darwin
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

    /// Parses a strict dotted-quad IPv4 address where every label is non-empty ASCII digits
    /// with no sign prefix, no multi-digit leading zeros (fail-closed against POSIX `inet_aton`
    /// octal interpretation ambiguity such as `010.0.0.1` / `0127.0.0.1`), and integer value
    /// strictly within `0...255`.
    private static func parseStrictIPv4Octets(_ host: String) -> (Int, Int, Int, Int)? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return nil }

        var octets: [Int] = []
        octets.reserveCapacity(4)
        for label in labels {
            guard !label.isEmpty,
                  !(label.count > 1 && label.first == "0"),
                  label.unicodeScalars.allSatisfy({ (0x30...0x39).contains($0.value) }),
                  let value = Int(label),
                  (0...255).contains(value)
            else {
                return nil
            }
            octets.append(value)
        }
        return (octets[0], octets[1], octets[2], octets[3])
    }

    /// Strictly checks whether `host` parses as the IPv6 loopback address (`::1` in any canonical/expanded form,
    /// e.g. `0:0:0:0:0:0:0:1`, `0000:0000:0000:0000:0000:0000:0000:0001`, `::0001`, or IPv4-mapped `::ffff:127.0.0.0/8`).
    private static func isStrictIPv6Loopback(_ host: String) -> Bool {
        guard host.contains(":"), !host.contains("%") else { return false }
        // Fail closed on IPv4-mapped IPv6 addresses with multi-digit leading zeros (e.g. `::ffff:0127.0.0.1`)
        if host.contains(".") {
            guard let lastColon = host.lastIndex(of: ":") else { return false }
            let ipv4Part = String(host[host.index(after: lastColon)...])
            guard parseStrictIPv4Octets(ipv4Part) != nil else { return false }
        }
        var addr = in6_addr()
        let result = host.withCString { inet_pton(AF_INET6, $0, &addr) }
        guard result == 1 else { return false }

        return withUnsafeBytes(of: &addr) { rawBytes in
            guard rawBytes.count == 16 else { return false }
            let isStandardLoopback = rawBytes[0..<15].allSatisfy({ $0 == 0 }) && rawBytes[15] == 1
            if isStandardLoopback { return true }
            let isIPv4MappedLoopback = rawBytes[0..<10].allSatisfy({ $0 == 0 })
                && rawBytes[10] == 0xFF
                && rawBytes[11] == 0xFF
                && rawBytes[12] == 127
            return isIPv4MappedLoopback
        }
    }

    /// Strictly returns `true` only for local loopback hosts (`localhost`, full `127.0.0.0/8`, and IPv6 loopback `::1`).
    /// `0.0.0.0`, LAN RFC1918, Tailscale CGNAT (`100.64.0.0/10`), and `.local` explicitly return `false`.
    static func isLoopbackHost(_ raw: String) -> Bool {
        guard let host = normalizedHost(raw) else { return false }
        if host == "localhost" {
            return true
        }
        if let octets = parseStrictIPv4Octets(host) {
            return octets.0 == 127
        }
        return isStrictIPv6Loopback(host)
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

        if isLoopbackHost(raw) || host == "0.0.0.0" {
            return true
        }
        if host.hasSuffix(".local") {
            let prefix = host.dropLast(".local".count)
            if !prefix.isEmpty && !prefix.hasSuffix(".") {
                return true
            }
        }
        if let octets = parseStrictIPv4Octets(host) {
            if octets.0 == 10 || octets.0 == 127 { return true }
            if octets.0 == 192 && octets.1 == 168 { return true }
            if octets.0 == 172 && (16...31).contains(octets.1) { return true }
            if octets.0 == 100 && (64...127).contains(octets.1) { return true }
        }
        return false
    }
}
