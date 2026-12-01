import Foundation

/// Unified, ReDoS-safe privacy guardrail shared by clipboard monitoring, local history persistence,
/// and error-message sanitization to detect or redact API keys, access tokens, Bearer credentials,
/// PEM private keys, JWTs, and credentialed database/broker connection URIs.
enum SensitiveContentGuard: Sendable {
    private static let secretPatterns: [NSRegularExpression] = [
        // OpenAI / Anthropic / Stripe-style sk-* keys
        #"(?<![A-Za-z0-9_-])sk-(?:proj|ant|live|test)-[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}"#,
        // Google API keys
        #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{20,}"#,
        // Google OAuth2 access tokens (ya29.*)
        #"(?<![A-Za-z0-9_-])ya29\.[0-9A-Za-z._-]{16,}"#,
        // GitHub personal / OAuth / fine-grained tokens
        #"(?<![A-Za-z0-9_-])(?:gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{20,})"#,
        // Slack tokens
        #"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"#,
        // AWS Access Key IDs (long-term AKIA & temporary STS ASIA)
        #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#,
        // HTTP Authorization header credentials (Basic / Bearer / Token), including JSON-quoted & escaped-JSON forms
        ##"(?i)(?<![A-Za-z0-9-])Authorization(?:\\{0,3}["'])?[ \t]{0,8}[:=][ \t]{0,8}(?:\\{0,3}["'])?(?:Basic|Bearer|Token)[ \t]{1,8}[^\s,;'"`}\]\\]{4,1024}"##,
        // Standalone HTTP Bearer authorization credentials
        #"(?i)(?<![A-Za-z0-9])Bearer[ \t]{1,16}[A-Za-z0-9._~+/=-]{12,2048}"#,
        // Echoed API / gateway auth headers (X-Gw-Token, x-api-key, api-key, x-auth-token), including JSON-quoted & escaped-JSON forms
        ##"(?i)(?<![A-Za-z0-9-])(?:x-gw-token|x-api-key|api-key|x-auth-token)(?:\\{0,3}["'])?[ \t]{0,8}[:=][ \t]{0,8}(?:\\{0,3}["'])?[^\s,;'"`}\]\\]{4,512}"##,
        // PEM private / secret key headers (strictly bounded character class, zero nested quantifiers)
        #"-----BEGIN [A-Z0-9 ]{0,48}KEY-----"#,
        // JSON Web Tokens (header.payload.signature)
        #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{6,}\.eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}(?![A-Za-z0-9_-])"#,
        // Credentialed HTTP(S)/WS(S) URLs with embedded userinfo (user:pass@host or token@host)
        ##"(?i)\b(?:https?|wss?)://[^\s/@"'<>]{1,256}@[^\s/@"'<>]{1,256}"##,
        // Sensitive URL query parameters (?key=..., &api_key=..., &token=..., &secret=..., &password=...)
        ##"(?i)[?&](?:key|api_key|apikey|token|access_token|secret|auth|password|passwd)=[^&\s#"'<>]{1,512}"##,
        // Credentialed database / message-broker connection URIs (user:pass@host or :pass@host)
        #"(?i)\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|rediss?|amqps?)://[^:\s/@]{0,128}:[^\s/@]{1,256}@[^\s/@]{1,256}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: []) }

    /// Returns `true` when `text` contains any recognized secret, token, private key header,
    /// or credentialed connection string.
    static func containsSensitiveSecret(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in secretPatterns {
            if regex.firstMatch(in: text, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }

    /// Alias for `containsSensitiveSecret(_:)`.
    static func isSensitive(_ text: String) -> Bool {
        containsSensitiveSecret(text)
    }

    /// Replaces recognized sensitive tokens/credentials in `text` with `"[REDACTED]"`.
    static func redactSensitiveSecrets(in text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        for regex in secretPatterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "[REDACTED]"
            )
        }
        return result
    }
}
