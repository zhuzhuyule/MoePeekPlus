import Defaults
import Foundation

/// Protocol family for custom LLM providers (extensible for future non-OpenAI protocols).
enum CustomLLMProtocol: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case openAIChatCompletions = "openai_chat_completions"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAIChatCompletions:
            "OpenAI Chat Completions"
        }
    }
}

/// Validates and sanitizes custom HTTP headers to defend against CRLF / control-character injection
/// and prevent overriding reserved transport headers.
enum HTTPHeaderSanitizer: Sendable {
    static let reservedHeaderNamesLowercased: Set<String> = [
        "host",
        "content-length",
        "content-type",
        "connection",
        "transfer-encoding",
    ]

    /// Returns `true` if `name` is a reserved HTTP header (case-insensitive).
    static func isReservedHeaderName(_ name: String) -> Bool {
        reservedHeaderNamesLowercased.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Validates a single header `(name, value)` pair for UI forms.
    /// Returns a user-facing error message when invalid, or `nil` when valid.
    static func validationError(name rawName: String, value rawValue: String) -> String? {
        if containsDisallowedControlCharacters(rawName) || containsDisallowedControlCharacters(rawValue) {
            return String(localized: "请求头名称或值不能包含换行符或控制字符")
        }
        let name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let value = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if name.isEmpty {
            return String(localized: "请求头名称不能为空")
        }
        if value.isEmpty {
            return String(localized: "请求头「\(name)」的值不能为空")
        }
        if !isValidHTTPToken(name) {
            return String(localized: "请求头名称「\(name)」包含非法字符")
        }
        if isReservedHeaderName(name) {
            return String(localized: "禁止覆盖保留 HTTP 请求头「\(name)」")
        }
        return nil
    }

    /// Sanitizes an arbitrary dictionary of custom headers before applying to a `URLRequest`:
    /// - rejects empty keys/values
    /// - strips/rejects `\r`, `\n`, and any control characters (CRLF injection defense)
    /// - rejects invalid HTTP header token names
    /// - blocks reserved transport headers (`Host`, `Content-Length`, `Content-Type`, `Connection`, `Transfer-Encoding`)
    ///   case-insensitively
    static func sanitizeHeaders(_ headers: [String: String]?) -> [String: String] {
        guard let headers, !headers.isEmpty else { return [:] }
        var sanitized: [String: String] = [:]
        var seenLowercased = Set<String>()
        for (rawName, rawValue) in headers.sorted(by: { $0.key < $1.key }) {
            guard !containsDisallowedControlCharacters(rawName),
                  !containsDisallowedControlCharacters(rawValue)
            else { continue }

            let name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let value = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !name.isEmpty,
                  !value.isEmpty,
                  isValidHTTPToken(name),
                  !isReservedHeaderName(name)
            else { continue }

            let lower = name.lowercased()
            guard seenLowercased.insert(lower).inserted else { continue }
            sanitized[name] = value
        }
        return sanitized
    }

    private static func containsDisallowedControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            let v = scalar.value
            if v == 0x0A || v == 0x0D || v == 0x00 || v == 0x7F {
                return true
            }
            // Reject ASCII control characters (excluding horizontal tab 0x09) and C1 control range
            if v < 0x20 && v != 0x09 {
                return true
            }
            if (0x80...0x9F).contains(v) {
                return true
            }
            return false
        }
    }

    /// RFC 7230 `tchar` check for HTTP header field names.
    private static func isValidHTTPToken(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            if (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                return true
            }
            switch v {
            case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
                return true
            default:
                return false
            }
        }
    }
}

struct CustomProviderDefinition: Codable, Hashable, Sendable, Defaults.Serializable {
    let id: String
    var name: String
    var defaultBaseURL: String
    var defaultModel: String
    var supportsVision: Bool
    var protocolKind: CustomLLMProtocol
    var customHeaders: [String: String]

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case defaultBaseURL
        case defaultModel
        case supportsVision
        case protocolKind
        case customHeaders
    }

    init(
        id: String = "custom_\(UUID().uuidString.lowercased())",
        name: String,
        defaultBaseURL: String,
        defaultModel: String,
        supportsVision: Bool = false,
        protocolKind: CustomLLMProtocol = .openAIChatCompletions,
        customHeaders: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.defaultBaseURL = defaultBaseURL
        self.defaultModel = defaultModel
        self.supportsVision = supportsVision
        self.protocolKind = protocolKind
        self.customHeaders = HTTPHeaderSanitizer.sanitizeHeaders(customHeaders)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.defaultBaseURL = try container.decode(String.self, forKey: .defaultBaseURL)
        self.defaultModel = try container.decode(String.self, forKey: .defaultModel)
        self.supportsVision = try container.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? false
        self.protocolKind = try container.decodeIfPresent(CustomLLMProtocol.self, forKey: .protocolKind) ?? .openAIChatCompletions
        let decodedHeaders = try container.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        self.customHeaders = HTTPHeaderSanitizer.sanitizeHeaders(decodedHeaders)
    }
}
