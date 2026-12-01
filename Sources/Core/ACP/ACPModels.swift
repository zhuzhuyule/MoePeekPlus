import Darwin
import Defaults
import Foundation

// MARK: - Core Enums

enum ACPProviderID: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case antigravity
    case opencode
    case gemini
    case claude
    case codex

    var id: String { rawValue }

    /// Provider ID registered inside `TranslationProviderRegistry`.
    var providerRegistryID: String {
        "acp_\(rawValue)"
    }

    /// Executable binary name on disk.
    var binaryName: String {
        switch self {
        case .antigravity: "agy"
        case .opencode: "opencode"
        case .gemini: "gemini"
        case .claude: "claude"
        case .codex: "codex"
        }
    }

    /// Human-readable display name shown in Settings and UI.
    var displayName: String {
        switch self {
        case .antigravity: "Antigravity (agy)"
        case .opencode: "OpenCode"
        case .gemini: "Gemini CLI"
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Concise badge suffix distinguishing the backing CLI binary.
    var shortLabel: String {
        binaryName
    }

    var tier: ACPAdapterTier {
        switch self {
        case .antigravity, .opencode, .gemini:
            return .tier1NativeACP
        case .claude, .codex:
            return .tier2CLIStream
        }
    }

    var isNativeACP: Bool {
        tier == .tier1NativeACP
    }

    /// Minimum required semantic version enforced before invocation.
    var minimumVersion: ACPSemanticVersion? {
        switch self {
        case .antigravity:
            return ACPSemanticVersion(major: 1, minor: 5, patch: 1)
        case .opencode, .gemini, .claude, .codex:
            return nil
        }
    }

    /// Canonical compliant read-only (`advisory`) command-line arguments.
    func canonicalArgs(modelID: String? = nil) -> [String] {
        // Security (CWE-88): only splice `modelID` into CLI argv when it strictly passes `ACPModelIDValidator`.
        let validatedModel: String? = {
            guard let modelID, !modelID.isEmpty, ACPModelIDValidator.isValid(modelID) else {
                return nil
            }
            return modelID
        }()
        switch self {
        case .antigravity:
            return ["acp", "--stdio", "--disable-telemetry"]
        case .opencode:
            return ["acp"]
        case .gemini:
            return ["--acp"]
        case .claude:
            var args = [
                "-p",
                "--output-format", "stream-json",
                "--verbose",
                "--tools", "",
                "--no-session-persistence",
            ]
            if let validatedModel {
                args.append(contentsOf: ["--model", validatedModel])
            }
            return args
        case .codex:
            var args = [
                "exec",
                "-s", "read-only",
                "--ephemeral",
                "--json",
                "--skip-git-repo-check",
            ]
            if let validatedModel {
                args.append(contentsOf: ["-m", validatedModel])
            }
            // Read prompt from stdin so sensitive text never appears in process arguments.
            args.append("-")
            return args
        }
    }

    /// Official zero-token preset model shortcuts for Tier 2 CLIs (`claude` / `codex`).
    /// Verified on **2026-12-01** against local `claude 2.1.312` (Anthropic active 2026 catalog)
    /// and local `codex-cli 0.165.0` (OpenAI 2026-12 Codex CLI active catalog) without consuming tokens.
    /// Tier 1 CLIs populate models dynamically via ACP `session/new` and persist them in `ACPModelCatalogCache`.
    var presetModels: [ACPModelInfo] {
        switch self {
        case .antigravity, .opencode, .gemini:
            return []
        case .claude:
            return [
                ACPModelInfo(id: "sonnet", name: "Claude Sonnet (稳定别名)"),
                ACPModelInfo(id: "opus", name: "Claude Opus (稳定别名)"),
                ACPModelInfo(id: "haiku", name: "Claude Haiku (稳定别名)"),
                ACPModelInfo(id: "fable", name: "Claude Fable (稳定别名)"),
                ACPModelInfo(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
                ACPModelInfo(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
                ACPModelInfo(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
                ACPModelInfo(id: "claude-fable-5-2", name: "Claude Fable 5.2"),
            ]
        case .codex:
            return [
                ACPModelInfo(id: "gpt-6.2-sol", name: "GPT-6.2 Sol（主力默认）"),
                ACPModelInfo(id: "gpt-6.2-astra", name: "GPT-6.2 Astra（强推理）"),
                ACPModelInfo(id: "gpt-6.1-sol", name: "GPT-6.1 Sol"),
                ACPModelInfo(id: "gpt-6.1-terra", name: "GPT-6.1 Terra（均衡）"),
                ACPModelInfo(id: "gpt-6-luna", name: "GPT-6 Luna（快速轻量）"),
                ACPModelInfo(id: "gpt-5.6-luna", name: "GPT-5.6 Luna（API 轻量）"),
            ]
        }
    }
}

enum ACPAdapterTier: String, Codable, Sendable, Equatable {
    case tier1NativeACP = "tier1_native_acp"
    case tier2CLIStream = "tier2_cli_stream"
}

/// Safety sandbox profile for ACP integrations.
/// Phase 3 enforces `.advisory` (strict read-only, zero FS/terminal permissions).
enum ACPSafetyProfile: String, Codable, Sendable, Equatable {
    case advisory
    case workspaceGuarded = "workspace_guarded"

    var isAllowedInPhase3: Bool {
        self == .advisory
    }
}

// MARK: - Semantic Version

struct ACPSemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String {
        "\(major).\(minor).\(patch)"
    }

    static func < (lhs: ACPSemanticVersion, rhs: ACPSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Extracts the first semantic version (`major.minor.patch`) from CLI `--version` output.
    static func parse(from raw: String) -> ACPSemanticVersion? {
        let pattern = #"(?<![0-9])(\d+)\.(\d+)\.(\d+)(?![0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard let match = regex.firstMatch(in: raw, options: [], range: range),
              match.numberOfRanges == 4,
              let majorRange = Range(match.range(at: 1), in: raw),
              let minorRange = Range(match.range(at: 2), in: raw),
              let patchRange = Range(match.range(at: 3), in: raw),
              let major = Int(raw[majorRange]),
              let minor = Int(raw[minorRange]),
              let patch = Int(raw[patchRange])
        else {
            return nil
        }
        return ACPSemanticVersion(major: major, minor: minor, patch: patch)
    }
}

// MARK: - Client Capabilities & Identity

struct ACPClientCapabilities: Codable, Equatable, Sendable {
    struct FileSystemCapabilities: Codable, Equatable, Sendable {
        let readTextFile: Bool
        let writeTextFile: Bool
    }

    let fs: FileSystemCapabilities
    let terminal: Bool

    /// Wire dictionary used in ACP `initialize` requests.
    var wireDictionary: [String: Any] {
        [
            "fs": [
                "readTextFile": fs.readTextFile,
                "writeTextFile": fs.writeTextFile,
            ],
            "terminal": terminal,
        ]
    }
}

/// Computes ACP `clientCapabilities` for a safety profile and provider.
/// - `.advisory`: unconditionally disables `fs.readTextFile`, `fs.writeTextFile`, and `terminal`.
/// - Guardrail A: Antigravity (`agy acp`) MUST keep `writeTextFile = false` even if future profiles
///   enable `workspaceGuarded`.
func capabilitiesForProfile(
    _ profile: ACPSafetyProfile,
    providerID: ACPProviderID? = nil
) -> ACPClientCapabilities {
    switch profile {
    case .advisory:
        return ACPClientCapabilities(
            fs: .init(readTextFile: false, writeTextFile: false),
            terminal: false
        )
    case .workspaceGuarded:
        return ACPClientCapabilities(
            fs: .init(
                readTextFile: true,
                writeTextFile: providerID == .antigravity ? false : true
            ),
            terminal: false
        )
    }
}

struct ACPClientIdentity: Codable, Equatable, Sendable {
    let name: String
    let version: String
    let title: String?

    init(name: String, version: String, title: String? = nil) {
        self.name = name
        self.version = version
        self.title = title
    }

    /// Honest default client identity for MoePeekPlus. Never spoofs editor names.
    static var moePeekPlus: ACPClientIdentity {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? "0.21.0"
        return ACPClientIdentity(
            name: AppIdentity.displayName,
            version: version,
            title: AppIdentity.displayName
        )
    }

    var wireDictionary: [String: Any] {
        var dict: [String: Any] = [
            "name": name,
            "version": version,
        ]
        if let title, !title.isEmpty {
            dict["title"] = title
        }
        return dict
    }
}

// MARK: - Agent Descriptor & Session Config

struct ACPAgentDescriptor: Equatable, Sendable {
    let id: ACPProviderID
    let displayName: String
    let tier: ACPAdapterTier
    let executablePath: String
    let args: [String]
    let env: [String: String]
    let nativeACP: Bool
    let minVersion: ACPSemanticVersion?
    let detectedVersion: ACPSemanticVersion?

    init(
        id: ACPProviderID,
        displayName: String? = nil,
        tier: ACPAdapterTier? = nil,
        executablePath: String,
        args: [String]? = nil,
        env: [String: String] = [:],
        nativeACP: Bool? = nil,
        minVersion: ACPSemanticVersion? = nil,
        detectedVersion: ACPSemanticVersion? = nil
    ) {
        self.id = id
        self.displayName = displayName ?? id.displayName
        self.tier = tier ?? id.tier
        self.executablePath = executablePath
        self.args = args ?? id.canonicalArgs()
        self.env = env
        self.nativeACP = nativeACP ?? id.isNativeACP
        self.minVersion = minVersion ?? id.minimumVersion
        self.detectedVersion = detectedVersion
    }
}

struct ACPSessionConfig: Equatable, Sendable {
    let agent: ACPAgentDescriptor
    let client: ACPClientIdentity
    let cwd: URL
    let safetyProfile: ACPSafetyProfile
    let handshakeTimeout: Duration
    let turnTimeout: Duration
    let modelID: String?

    init(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity = .moePeekPlus,
        cwd: URL,
        safetyProfile: ACPSafetyProfile = .advisory,
        handshakeTimeout: Duration = .seconds(12),
        turnTimeout: Duration = .seconds(900),
        modelID: String? = nil
    ) {
        self.agent = agent
        self.client = client
        self.cwd = cwd
        self.safetyProfile = safetyProfile
        self.handshakeTimeout = handshakeTimeout
        self.turnTimeout = turnTimeout
        self.modelID = modelID
    }
}

// MARK: - Protocol Metadata & Events

struct ACPPermissionOption: Equatable, Sendable {
    let optionId: String
    let name: String
    let kind: String?
}

struct ACPPermissionRequest: Equatable, Sendable {
    let requestId: String
    let sessionId: String
    let toolTitle: String
    let kind: String?
    let options: [ACPPermissionOption]
}

enum ACPPermissionDecision: Equatable, Sendable {
    case cancelled
    case selected(optionId: String)

    var wireDictionary: [String: Any] {
        switch self {
        case .cancelled:
            return ["outcome": "cancelled"]
        case let .selected(optionId):
            return ["outcome": "selected", "optionId": optionId]
        }
    }
}

struct ACPModelInfo: Codable, Equatable, Hashable, Sendable, Identifiable, Defaults.Serializable {
    let id: String
    let name: String

    /// Human-readable label shown inside model picker menus.
    var pickerDisplayLabel: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || trimmedName == id {
            return id
        }
        return "\(trimmedName) (\(id))"
    }
}

/// Persisted model catalog for an ACP CLI provider (survives Settings reopen & app relaunch).
/// Strict fail-closed model ID whitelist validator (CWE-88 defense).
/// Matches `^[A-Za-z0-9][A-Za-z0-9._:/@-]{0,127}$` strictly on the raw string (never trims first).
enum ACPModelIDValidator: Sendable {
    static let maxLength = 128

    /// Returns `true` iff `raw` strictly matches `^[A-Za-z0-9][A-Za-z0-9._:/@-]{0,127}$`.
    static func isValid(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard !bytes.isEmpty, bytes.count <= maxLength else { return false }
        guard isASCIIAlphaNum(bytes[0]) else { return false }
        for b in bytes {
            if !isAllowedModelIDByte(b) {
                return false
            }
        }
        return true
    }

    /// Validates `raw` and returns it unchanged, or throws `ACPError.complianceViolation`.
    @discardableResult
    static func validate(_ raw: String) throws -> String {
        guard isValid(raw) else {
            throw ACPError.complianceViolation(
                reason: "Invalid model ID (must match ^[A-Za-z0-9][A-Za-z0-9._:/@-]{0,127}$ without leading '-', whitespace, or control chars)."
            )
        }
        return raw
    }

    /// Returns a Chinese inline error message for UI display, or `nil` if empty (follow default) or valid.
    static func validationErrorMessage(for raw: String) -> String? {
        if raw.isEmpty {
            return nil
        }
        if isValid(raw) {
            return nil
        }
        if raw.hasPrefix("-") {
            return "模型 ID 不能以「-」开头（防命令行参数注入）"
        }
        if raw.utf8.count > maxLength {
            return "模型 ID 长度不能超过 \(maxLength) 个字符"
        }
        if raw.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 0x20 || $0.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return "模型 ID 不能包含空格、换行或控制字符"
        }
        return "模型 ID 仅支持以字母/数字开头，包含字母、数字及 . _ : / @ -"
    }

    private static func isASCIIAlphaNum(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) // 0-9
            || (b >= 0x41 && b <= 0x5A) // A-Z
            || (b >= 0x61 && b <= 0x7A) // a-z
    }

    private static func isAllowedModelIDByte(_ b: UInt8) -> Bool {
        if isASCIIAlphaNum(b) { return true }
        switch b {
        case 0x2E, // .
             0x5F, // _
             0x3A, // :
             0x2F, // /
             0x40, // @
             0x2D: // -
            return true
        default:
            return false
        }
    }
}

/// Persisted model catalog for an ACP CLI provider (survives Settings reopen & app relaunch).
struct ACPModelCatalogCache: Codable, Equatable, Hashable, Sendable, Defaults.Serializable {
    static let maxModelCount = 200
    static let maxModelIDLength = ACPModelIDValidator.maxLength
    static let maxModelNameLength = 160

    var models: [ACPModelInfo]
    var currentModelId: String?
    var updatedAt: Date?

    static let empty = ACPModelCatalogCache(models: [], currentModelId: nil, updatedAt: nil)

    init(models: [ACPModelInfo] = [], currentModelId: String? = nil, updatedAt: Date? = nil) {
        self.models = models
        self.currentModelId = currentModelId
        self.updatedAt = updatedAt
    }

    var isEmpty: Bool {
        models.isEmpty
    }

    var trimmedCurrentModelId: String? {
        guard let currentModelId, !currentModelId.isEmpty, ACPModelIDValidator.isValid(currentModelId) else {
            return nil
        }
        return currentModelId
    }

    /// Strips `\0` and control characters, trims whitespace, and caps display names at `maxModelNameLength`.
    static func sanitizeDisplayName(_ raw: String, fallbackID: String) -> String {
        let filteredScalars = raw.unicodeScalars.filter { scalar in
            scalar.value != 0 && !CharacterSet.controlCharacters.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallbackID }
        if cleaned.count <= maxModelNameLength {
            return cleaned
        }
        return String(cleaned.prefix(maxModelNameLength))
    }

    /// Defensive bounds & sanitization: caps at 200 unique models, enforces valid `id` (<= 128 chars),
    /// sanitizes `name` (<= 160 chars, strips `\0`/control chars), and validates `currentModelId`.
    func sanitized() -> ACPModelCatalogCache {
        var result: [ACPModelInfo] = []
        result.reserveCapacity(min(models.count, Self.maxModelCount))
        var seen = Set<String>()

        for item in models {
            if result.count >= Self.maxModelCount { break }
            guard ACPModelIDValidator.isValid(item.id),
                  seen.insert(item.id).inserted
            else { continue }
            let cleanName = Self.sanitizeDisplayName(item.name, fallbackID: item.id)
            result.append(ACPModelInfo(id: item.id, name: cleanName))
        }

        let cleanCurrentID: String?
        if let currentModelId, ACPModelIDValidator.isValid(currentModelId) {
            cleanCurrentID = currentModelId
        } else {
            cleanCurrentID = nil
        }

        return ACPModelCatalogCache(
            models: result,
            currentModelId: cleanCurrentID,
            updatedAt: updatedAt
        )
    }

    func displayLabel(forModelID modelID: String) -> String {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let matched = models.first(where: { $0.id == trimmed }) else { return trimmed }
        let trimmedName = matched.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName.isEmpty ? matched.id : trimmedName
    }
}

struct ACPConfigOption: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let category: String?
    let currentValue: String?
    let options: [ACPModelInfo]
}

struct ACPAuthMethod: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let description: String?
}

struct ACPAgentInfo: Equatable, Sendable {
    let name: String
    let title: String?
    let version: String?
}

struct ACPProbeResult: Equatable, Sendable {
    let protocolVersion: Int
    let agentInfo: ACPAgentInfo?
    let authMethods: [ACPAuthMethod]
    let latencyMs: Int
}

struct ACPSessionInfo: Equatable, Sendable {
    let sessionId: String
    let currentModelId: String?
    let availableModels: [ACPModelInfo]
    let currentModeId: String?
    let configOptions: [ACPConfigOption]
}

/// Unified 9-state streaming event union across Tier 1 ACP and Tier 2 CLI stream adapters.
enum UnifiedAcpEvent: Equatable, Sendable {
    case status(message: String)
    case thoughtDelta(text: String)
    case textDelta(text: String)
    case toolCall(toolCallId: String, title: String, status: String)
    case permissionRequested(ACPPermissionRequest)
    case permissionResolved(requestId: String, decision: ACPPermissionDecision)
    case usage(inputTokens: Int?, outputTokens: Int?, totalTokens: Int?)
    case done(stopReason: String)
    case error(code: String, message: String, retryable: Bool)
}

// MARK: - Errors & Sanitizer

enum ACPError: LocalizedError, Equatable, Sendable {
    case binaryNotFound(provider: ACPProviderID)
    case versionBelowMinimum(provider: ACPProviderID, detected: String, required: String)
    case complianceViolation(reason: String)
    case handshakeFailed(message: String)
    case rateLimited(statusCode: Int, message: String)
    case emptyCompletion(stopReason: String)
    case bufferLimitExceeded(stream: String, limitBytes: Int)
    case timeout(operation: String)
    case cancelled
    case authenticationRequired(provider: ACPProviderID, message: String)
    case processExited(code: Int32, stderr: String)
    case protocolError(code: Int, message: String)
    case sessionNotFound(sessionId: String)

    /// Returns `true` when `text` contains common ACP/CLI authentication-required phrases (case-insensitive).
    static func isAuthenticationRequiredText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("authentication required")
            || lower.contains("provider authentication required")
            || lower.contains("unauthenticated")
            || lower.contains("login required")
            || lower.contains("not authenticated")
    }

    /// Returns `true` when an ACP JSON-RPC error code/message indicates missing CLI/provider authentication.
    static func isAuthenticationRequired(rpcCode: Int?, message: String) -> Bool {
        if rpcCode == -32000 {
            return true
        }
        return isAuthenticationRequiredText(message)
    }

    /// Returns `true` when a normalized event error code string/message indicates missing authentication.
    static func isAuthenticationRequired(codeString: String?, message: String) -> Bool {
        if let codeString, codeString.trimmingCharacters(in: .whitespacesAndNewlines) == "-32000" {
            return true
        }
        return isAuthenticationRequiredText(message)
    }

    var errorDescription: String? {
        switch self {
        case let .binaryNotFound(provider):
            return String(localized: "未找到本机 \(provider.displayName) CLI（\(provider.binaryName)），请先安装并登录后重试。")
        case let .versionBelowMinimum(provider, detected, required):
            return String(localized: "\(provider.displayName) 版本过低（当前 \(detected)，需 >= \(required)），请执行 \(provider.binaryName) update 升级。")
        case let .complianceViolation(reason):
            return String(localized: "ACP 安全合规校验失败：\(ACPErrorSanitizer.sanitize(reason))")
        case let .handshakeFailed(message):
            return String(localized: "ACP 握手失败：\(ACPErrorSanitizer.sanitize(message))")
        case let .rateLimited(statusCode, message):
            let clean = ACPErrorSanitizer.sanitize(message)
            return clean.isEmpty
                ? String(localized: "请求触发限流（HTTP \(statusCode)），请稍后重试。")
                : String(localized: "请求触发限流（HTTP \(statusCode)）：\(clean)")
        case let .emptyCompletion(stopReason):
            return String(localized: "本地 CLI 返回空回复（stopReason=\(stopReason)），请重试或切换模型。")
        case let .bufferLimitExceeded(stream, limitBytes):
            return String(localized: "本地 CLI \(stream) 输出超过单行安全上限（\(limitBytes) bytes），已中止。")
        case let .timeout(operation):
            return String(localized: "本地 CLI \(operation) 超时，请检查 CLI 状态或取消后重试。")
        case .cancelled:
            return String(localized: "已取消本地 CLI 请求。")
        case let .authenticationRequired(provider, message):
            let clean = ACPErrorSanitizer.sanitize(message)
            let guidance: String = switch provider {
            case .opencode:
                String(localized: "OpenCode 当前模型所属服务商尚未登录认证。请在终端运行 `opencode auth login` 完成服务商登录，或切换至已认证 / 带 Free 徽标的免费模型。")
            case .gemini:
                String(localized: "Gemini CLI 尚未登录认证。请在终端运行 `gemini` 完成 Google 账号登录。")
            case .antigravity:
                String(localized: "Antigravity 尚未登录认证。请打开 Antigravity 完成登录（确认账号已登录且 agy >= 1.5.1）。")
            case .claude:
                String(localized: "Claude Code 尚未登录认证。请在终端运行 `claude` 完成登录认证。")
            case .codex:
                String(localized: "Codex CLI 尚未登录认证。请在终端运行 `codex login` 完成登录认证。")
            }
            let envNote = String(localized: "注意：桌面应用不会继承终端 .zshrc 中的临时 API Key 环境变量，请使用 CLI 原生登录态。")
            if clean.isEmpty {
                return "\(guidance) \(envNote)"
            }
            return "\(guidance) \(envNote)（\(clean)）"
        case let .processExited(code, stderr):
            let clean = ACPErrorSanitizer.sanitize(stderr)
            return clean.isEmpty
                ? String(localized: "本地 CLI 进程异常退出（code=\(code)）。")
                : String(localized: "本地 CLI 进程异常退出（code=\(code)）：\(clean)")
        case let .protocolError(code, message):
            return String(localized: "ACP 协议错误（\(code)）：\(ACPErrorSanitizer.sanitize(message))")
        case let .sessionNotFound(sessionId):
            return String(localized: "ACP 会话不存在：\(sessionId)")
        }
    }
}

/// Sanitizes ACP/CLI errors and diagnostics before logging or UI display:
/// - Redacts `$HOME` path prefixes to `~`
/// - Redacts email addresses
/// - Redacts `ya29.*`, `sk-*`, `AIza*`, `gh*_*`, `Bearer`, JWT, PEM, and DB URI secrets
/// - Collapses control chars & enforces length bounds via `TranslationError.sanitizedErrorMessage`
enum ACPErrorSanitizer: Sendable {
    private static let emailRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,24}(?![A-Za-z0-9._%+-])"#,
        options: []
    )

    private static let ya29Regex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])ya29\.[0-9A-Za-z._-]{16,}"#,
        options: []
    )

    static func sanitize(
        _ raw: String,
        homeDirectory: String = NSHomeDirectory(),
        maxLength: Int = TranslationError.maxErrorMessageLength
    ) -> String {
        guard !raw.isEmpty else { return "" }
        var text = redactHomePath(raw, homeDirectory: homeDirectory)

        if let ya29Regex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = ya29Regex.stringByReplacingMatches(
                in: text,
                options: [],
                range: range,
                withTemplate: "[REDACTED]"
            )
        }

        if let emailRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = emailRegex.stringByReplacingMatches(
                in: text,
                options: [],
                range: range,
                withTemplate: "[REDACTED_EMAIL]"
            )
        }

        return TranslationError.sanitizedErrorMessage(text, maxLength: maxLength)
    }

    /// Replaces user home directory prefix occurrences with `~` for privacy-safe display.
    static func redactHomePath(_ raw: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let trimmedHome = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast())
            : homeDirectory
        guard !trimmedHome.isEmpty, trimmedHome != "/" else { return raw }
        return raw.replacingOccurrences(of: trimmedHome, with: "~")
    }
}

// MARK: - Compliance Validator

enum ACPComplianceValidator: Sendable {
    static let forbiddenSpoofedClientNames: Set<String> = ["zed", "jetbrains", "xcode"]

    /// Validates all Phase 3 read-only & anti-ban compliance invariants prior to spawning any subprocess.
    static func assertCompliantSessionConfig(
        _ config: ACPSessionConfig,
        allowWorkspaceGuarded: Bool = false
    ) throws {
        // 1. Phase 3 restricts safety profile strictly to `.advisory`.
        if !allowWorkspaceGuarded, !config.safetyProfile.isAllowedInPhase3 {
            throw ACPError.complianceViolation(
                reason: "Phase 3 only allows `.advisory` read-only safety profile."
            )
        }

        // 2. Honest clientInfo.name — spoofing zed / jetbrains / xcode is forbidden.
        let normalizedClientName = config.client.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalizedClientName.isEmpty {
            throw ACPError.complianceViolation(reason: "clientInfo.name must not be empty.")
        }
        if forbiddenSpoofedClientNames.contains(normalizedClientName) {
            throw ACPError.complianceViolation(
                reason: "Spoofing clientInfo.name \"\(config.client.name)\" (zed/jetbrains/xcode) is forbidden."
            )
        }

        // 3. Scan executable, args, and env for forbidden direct private endpoints or OAuth token extraction.
        let inspectedTokens = [config.agent.executablePath]
            + config.agent.args
            + config.agent.env.keys
            + config.agent.env.values

        for token in inspectedTokens {
            let lower = token.lowercased()
            if lower.contains("v1internal") || lower.contains("cloudcode-pa.googleapis.com") {
                throw ACPError.complianceViolation(
                    reason: "Direct v1internal private endpoint calls are strictly forbidden."
                )
            }
            if lower.contains("/.gemini") || lower.contains("~/.gemini")
                || lower.contains("oauth_creds") || lower.contains("google_accounts.json")
            {
                throw ACPError.complianceViolation(
                    reason: "Reading or proxying ~/.gemini OAuth token files is strictly forbidden."
                )
            }
        }

        // 3b. Strict modelID validation (config.modelID and CLI `--model` / `-m` flags).
        if let rawModelID = config.modelID, !rawModelID.isEmpty {
            _ = try ACPModelIDValidator.validate(rawModelID)
        }

        // 4. Provider-specific CLI flag invariants.
        let args = config.agent.args
        try validateModelFlags(args: args, allowShortM: config.agent.id == .codex)

        switch config.agent.id {
        case .antigravity:
            if args.contains(where: { arg in
                let lower = arg.lowercased()
                return lower == "--override_user_agent_name"
                    || lower.hasPrefix("--override_user_agent_name=")
                    || lower.contains("--override_user_agent_name")
            }) {
                throw ACPError.complianceViolation(
                    reason: "`--override_user_agent_name` is strictly forbidden for Antigravity (`agy`)."
                )
            }
            guard args.contains("--stdio"), args.contains("--disable-telemetry") else {
                throw ACPError.complianceViolation(
                    reason: "Antigravity (`agy`) must include both `--stdio` and `--disable-telemetry`."
                )
            }
            if let required = config.agent.minVersion {
                guard let detected = config.agent.detectedVersion else {
                    throw ACPError.versionBelowMinimum(
                        provider: .antigravity,
                        detected: "unknown",
                        required: required.description
                    )
                }
                if detected < required {
                    throw ACPError.versionBelowMinimum(
                        provider: .antigravity,
                        detected: detected.description,
                        required: required.description
                    )
                }
            }

        case .opencode:
            guard args.contains("acp") else {
                throw ACPError.complianceViolation(reason: "OpenCode must invoke `acp` subcommand.")
            }

        case .gemini:
            if args.contains(where: { $0 == "--experimental-acp" || $0.hasPrefix("--experimental-acp=") }) {
                throw ACPError.complianceViolation(
                    reason: "Deprecated `--experimental-acp` is forbidden for Gemini CLI; use `--acp`."
                )
            }
            guard args.contains("--acp") else {
                throw ACPError.complianceViolation(reason: "Gemini CLI must include `--acp`.")
            }

        case .claude:
            let forbiddenClaudeFlags: Set<String> = [
                "--dangerously-skip-permissions",
                "--allow-dangerously-skip-permissions",
                "--permission-mode",
                "--allowedtools",
                "--allowed-tools",
                "--permission-prompt-tool",
                "--add-dir",
            ]
            for arg in args {
                let lower = arg.lowercased()
                let flagHead = lower.split(separator: "=", maxSplits: 1).first.map(String.init) ?? lower
                if forbiddenClaudeFlags.contains(flagHead) {
                    throw ACPError.complianceViolation(
                        reason: "Forbidden Claude CLI privilege/permission flag `\(arg)` is blocked in read-only advisory mode."
                    )
                }
            }

            let toolsOccurrences = extractFlagValues(args, flags: ["--tools"])
            guard toolsOccurrences.count == 1, toolsOccurrences[0] == "" else {
                throw ACPError.complianceViolation(
                    reason: "Claude Code Track B must include `--tools \"\"` exactly once with an empty value."
                )
            }

            let outputFormatOccurrences = extractFlagValues(args, flags: ["--output-format"])
            guard outputFormatOccurrences.count == 1, outputFormatOccurrences[0] == "stream-json" else {
                throw ACPError.complianceViolation(
                    reason: "Claude Code Track B must include `--output-format stream-json` exactly once."
                )
            }

            guard args.contains("-p"),
                  args.contains("--verbose"),
                  args.contains("--no-session-persistence")
            else {
                throw ACPError.complianceViolation(
                    reason: "Claude Code Track B must include `-p --output-format stream-json --verbose --tools \"\" --no-session-persistence`."
                )
            }

        case .codex:
            let forbiddenCodexFlags: Set<String> = [
                "--dangerously-bypass-approvals-and-sandbox",
                "--full-auto",
                "--yolo",
                "-a",
                "--ask-for-approval",
                "--add-dir",
            ]
            for arg in args {
                let lower = arg.lowercased()
                let flagHead = lower.split(separator: "=", maxSplits: 1).first.map(String.init) ?? lower
                if forbiddenCodexFlags.contains(flagHead) {
                    throw ACPError.complianceViolation(
                        reason: "Forbidden Codex CLI privilege/sandbox bypass flag `\(arg)` is blocked in read-only advisory mode."
                    )
                }
            }

            // Reject `-c` / `--config` overrides attempting to alter sandbox or approval policy.
            let configOverrides = extractFlagValues(args, flags: ["-c", "--config"])
            for rawOverride in configOverrides {
                guard let overrideVal = rawOverride else {
                    throw ACPError.complianceViolation(reason: "Codex `-c`/`--config` flag missing value.")
                }
                let lower = overrideVal.lowercased()
                if lower.contains("sandbox_mode")
                    || lower.contains("approval_policy")
                    || lower.contains("sandbox_permissions")
                {
                    throw ACPError.complianceViolation(
                        reason: "Codex config override `\(overrideVal)` targeting sandbox/approval policy is forbidden."
                    )
                }
            }

            // Enforce `-s` / `--sandbox` appears exactly once and is strictly `read-only`.
            let sandboxOccurrences = extractFlagValues(args, flags: ["-s", "--sandbox"])
            guard sandboxOccurrences.count == 1, sandboxOccurrences[0] == "read-only" else {
                throw ACPError.complianceViolation(
                    reason: "Codex Track B must include `-s read-only` (or `--sandbox read-only`) exactly once."
                )
            }

            guard args.first == "exec" || args.contains("exec"),
                  args.contains("--ephemeral"),
                  args.contains("--json")
            else {
                throw ACPError.complianceViolation(
                    reason: "Codex Track B must include `exec -s read-only --ephemeral --json`."
                )
            }
        }

        // 5. Working directory isolation: reject `/`, `$HOME`, and symbolic links.
        let rawCWDPath = config.cwd.path
        let standardizedCWD = config.cwd.standardizedFileURL.path
        let resolvedCWD = config.cwd.resolvingSymlinksInPath().standardizedFileURL.path
        let homeURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let standardizedHome = homeURL.standardizedFileURL.path
        let resolvedHome = homeURL.resolvingSymlinksInPath().standardizedFileURL.path

        if standardizedCWD.isEmpty || standardizedCWD == "/" || resolvedCWD == "/" {
            throw ACPError.complianceViolation(reason: "Session cwd must not be filesystem root `/`.")
        }
        if standardizedCWD == standardizedHome || resolvedCWD == resolvedHome {
            throw ACPError.complianceViolation(reason: "Session cwd must not be user home directory ($HOME).")
        }
        let lstatPath = rawCWDPath.count > 1 && rawCWDPath.hasSuffix("/")
            ? String(rawCWDPath.dropLast())
            : rawCWDPath
        var statBuf = stat()
        if Darwin.lstat(lstatPath, &statBuf) == 0, (statBuf.st_mode & S_IFMT) == S_IFLNK {
            throw ACPError.complianceViolation(reason: "Session cwd must not be a symbolic link.")
        }
    }

    private static func validateModelFlags(args: [String], allowShortM: Bool) throws {
        let modelFlags: Set<String> = allowShortM ? ["--model", "-m"] : ["--model"]
        let occurrences = extractFlagValues(args, flags: modelFlags)
        if occurrences.count > 1 {
            throw ACPError.complianceViolation(reason: "Duplicate `--model`/`-m` flags are forbidden.")
        }
        for maybeValue in occurrences {
            guard let val = maybeValue else {
                throw ACPError.complianceViolation(reason: "Model flag missing value.")
            }
            _ = try ACPModelIDValidator.validate(val)
        }
    }

    /// Extracts all values for a set of flags across both `--flag value` and `--flag=value` forms.
    /// A `nil` element means the flag appeared at the end of `args` without a value.
    private static func extractFlagValues(_ args: [String], flags: Set<String>) -> [String?] {
        var values: [String?] = []
        var idx = args.startIndex
        while idx < args.endIndex {
            let token = args[idx]
            if flags.contains(token) {
                let next = args.index(after: idx)
                if next < args.endIndex {
                    values.append(args[next])
                    idx = args.index(after: next)
                } else {
                    values.append(nil)
                    idx = next
                }
                continue
            }
            if let eqIdx = token.firstIndex(of: "=") {
                let head = String(token[..<eqIdx])
                if flags.contains(head) {
                    let valStart = token.index(after: eqIdx)
                    values.append(String(token[valStart...]))
                    idx = args.index(after: idx)
                    continue
                }
            }
            idx = args.index(after: idx)
        }
        return values
    }
}

// MARK: - Unified Adapter Protocol

protocol UnifiedAcpAdapter: Sendable {
    var id: ACPProviderID { get }
    var tier: ACPAdapterTier { get }

    func probe(
        agent: ACPAgentDescriptor,
        client: ACPClientIdentity,
        timeout: Duration
    ) async throws -> ACPProbeResult

    func openSession(config: ACPSessionConfig) async throws -> ACPSessionInfo

    func setConfigOption(sessionId: String, optionId: String, value: String) async throws

    func prompt(
        sessionId: String,
        prompt: String,
        modelId: String?,
        timeout: Duration
    ) -> AsyncThrowingStream<UnifiedAcpEvent, Error>

    func cancelTurn(sessionId: String) async

    func closeSession(sessionId: String) async
}
