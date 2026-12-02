import AVFoundation
import Defaults
import Foundation
import Observation
import SwiftUI

// MARK: - Pluggable Audio Player Protocol (Silent & Mockable in Headless Tests)

protocol TTSAudioPlayer: AnyObject, Sendable {
    @MainActor func play(data: Data) async throws
    @MainActor func stop()
}

/// Production AVFoundation audio player with single-resume continuation safety and zero retain cycles.
final class AVFoundationTTSAudioPlayer: NSObject, TTSAudioPlayer, AVAudioPlayerDelegate, @unchecked Sendable {
    private var player: AVAudioPlayer?
    private var continuation: CheckedContinuation<Void, Error>?
    private var pendingResult: Result<Void, Error>?
    private let lock = NSLock()

    @MainActor func play(data: Data) async throws {
        stop()

        let audioPlayer: AVAudioPlayer
        do {
            audioPlayer = try AVAudioPlayer(data: data)
        } catch {
            throw TTSError.playbackFailed(
                SensitiveContentGuard.redactSensitiveSecrets(in: error.localizedDescription)
            )
        }

        resetPlaybackState()

        audioPlayer.delegate = self
        player = audioPlayer
        guard audioPlayer.prepareToPlay(), audioPlayer.play() else {
            audioPlayer.delegate = nil
            player = nil
            throw TTSError.playbackFailed(String(localized: "Unable to play synthesized audio."))
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let result = self.pendingResult {
                    self.pendingResult = nil
                    lock.unlock()
                    cont.resume(with: result)
                } else {
                    self.continuation = cont
                    lock.unlock()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    @MainActor func stop() {
        let hadActivePlayer = (player != nil)
        player?.delegate = nil
        player?.stop()
        player = nil
        if hadActivePlayer {
            resumeOnce(with: .success(()))
        } else {
            lock.lock()
            let cont = continuation
            continuation = nil
            pendingResult = nil
            lock.unlock()
            cont?.resume(with: .success(()))
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        if flag {
            resumeOnce(with: .success(()))
        } else {
            resumeOnce(with: .failure(TTSError.playbackFailed(String(localized: "Audio playback did not complete."))))
        }
        Task { @MainActor [weak self] in
            if let current = self?.player, ObjectIdentifier(current) == finishedID {
                self?.player = nil
            }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failedID = ObjectIdentifier(player)
        let message = SensitiveContentGuard.redactSensitiveSecrets(
            in: error?.localizedDescription ?? String(localized: "Audio decode error.")
        )
        resumeOnce(with: .failure(TTSError.playbackFailed(message)))
        Task { @MainActor [weak self] in
            if let current = self?.player, ObjectIdentifier(current) == failedID {
                self?.player = nil
            }
        }
    }

    private func resetPlaybackState() {
        lock.lock()
        continuation = nil
        pendingResult = nil
        lock.unlock()
    }

    private func resumeOnce(with result: Result<Void, Error>) {
        lock.lock()
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            cont.resume(with: result)
        } else {
            if pendingResult == nil {
                pendingResult = result
            }
            lock.unlock()
        }
    }
}

// MARK: - Voice Option & Quick Presets

struct OpenAITTSVoiceOption: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let detail: String?
    let isFromGateway: Bool

    init(id: String, displayName: String? = nil, detail: String? = nil, isFromGateway: Bool = false) {
        self.id = id
        let trimmedDisplay = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.displayName = trimmedDisplay.isEmpty ? id : trimmedDisplay
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.detail = trimmedDetail.isEmpty ? nil : trimmedDetail
        self.isFromGateway = isFromGateway
    }

    var chipLabel: String {
        if displayName.lowercased() == id.lowercased() {
            return id
        }
        return displayName
    }
}

enum OpenAITTSPreset: String, CaseIterable, Identifiable, Sendable {
    case edgeTTS
    case audio8
    case custom

    static let edgeTTSBaseURL = "https://gw.ause.cc/tts/v1"
    static let audio8BaseURL = "https://gw.ause.cc/tts-audio8-oai/v1"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .edgeTTS: "gw.ause.cc Edge-TTS"
        case .audio8: "gw.ause.cc Audio8"
        case .custom: String(localized: "自定义")
        }
    }

    var baseURL: String? {
        switch self {
        case .edgeTTS: Self.edgeTTSBaseURL
        case .audio8: Self.audio8BaseURL
        case .custom: nil
        }
    }

    var suggestedVoice: String? {
        switch self {
        case .edgeTTS: "yunxi"
        case .audio8: "zh_default"
        case .custom: nil
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .edgeTTS:
            ["tts-1", "tts-1-hd"]
        case .audio8:
            ["tts-1", "tts-1-hd"]
        case .custom:
            ["tts-1", "tts-1-hd", "gpt-4o-mini-tts"]
        }
    }

    var suggestedVoices: [OpenAITTSVoiceOption] {
        switch self {
        case .edgeTTS:
            [
                OpenAITTSVoiceOption(id: "yunxi", displayName: "云希 (yunxi)", detail: "中文男声 · 自然流畅"),
                OpenAITTSVoiceOption(id: "xiaoxiao", displayName: "晓晓 (xiaoxiao)", detail: "中文女声 · 温暖清晰"),
                OpenAITTSVoiceOption(id: "yunyang", displayName: "云扬 (yunyang)", detail: "中文男声 · 播音新闻"),
                OpenAITTSVoiceOption(id: "xiaoyi", displayName: "晓伊 (xiaoyi)", detail: "中文女声 · 活泼轻快"),
                OpenAITTSVoiceOption(id: "jenny", displayName: "Jenny (jenny)", detail: "美式英语女声"),
                OpenAITTSVoiceOption(id: "guy", displayName: "Guy (guy)", detail: "美式英语男声"),
                OpenAITTSVoiceOption(id: "aria", displayName: "Aria (aria)", detail: "美式英语女声 · 表现力"),
                OpenAITTSVoiceOption(id: "nanami", displayName: "Nanami (nanami)", detail: "日语女声"),
            ]
        case .audio8:
            [
                OpenAITTSVoiceOption(id: "zh_default", displayName: "中文默认 (zh_default)", detail: "Audio8 中文推荐"),
                OpenAITTSVoiceOption(id: "en_default", displayName: "英文默认 (en_default)", detail: "Audio8 英文推荐"),
                OpenAITTSVoiceOption(id: "alloy", displayName: "Alloy (alloy)", detail: "OpenAI 兼容别名"),
                OpenAITTSVoiceOption(id: "nova", displayName: "Nova (nova)", detail: "OpenAI 兼容别名"),
            ]
        case .custom:
            [
                OpenAITTSVoiceOption(id: "alloy", displayName: "Alloy", detail: "中性均衡 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "ash", displayName: "Ash", detail: "沉稳男声 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "ballad", displayName: "Ballad", detail: "柔和叙事 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "coral", displayName: "Coral", detail: "清晰明快 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "echo", displayName: "Echo", detail: "低沉男声 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "fable", displayName: "Fable", detail: "英式叙事 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "nova", displayName: "Nova", detail: "自然女声 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "onyx", displayName: "Onyx", detail: "浑厚男声 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "sage", displayName: "Sage", detail: "知性冷静 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "shimmer", displayName: "Shimmer", detail: "轻柔女声 · OpenAI 标准"),
                OpenAITTSVoiceOption(id: "verse", displayName: "Verse", detail: "生动朗读 · OpenAI 标准"),
            ]
        }
    }

    var guideDescription: String {
        switch self {
        case .edgeTTS:
            String(localized: "Edge-TTS 兼容网关：填写 Key 后可点「拉取模型与音色」同步网关实时列表，也支持短别名（yunxi / xiaoxiao）或完整 Azure 音色名。")
        case .audio8:
            String(localized: "Audio8 语音网关：填写 Key 后可点「拉取模型与音色」获取该网关可用模型与音色清单。")
        case .custom:
            String(localized: "支持任意 OpenAI / OneAPI / Kokoro / CosyVoice 兼容网关：点击「拉取模型与音色」将自动探测 /models 与 /audio/voices（或 /voices）。")
        }
    }

    static func matching(baseURL: String) -> OpenAITTSPreset {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        if trimmed == edgeTTSBaseURL.lowercased() {
            return .edgeTTS
        }
        if trimmed == audio8BaseURL.lowercased() {
            return .audio8
        }
        return .custom
    }
}

// MARK: - OpenAI-Compatible TTS Provider

/// Lightweight OpenAI-compatible HTTP/HTTPS TTS provider (`POST .../audio/speech`).
/// Supports both public HTTPS gateways and private LAN/Tailscale HTTP servers, stores Bearer Token
/// exclusively in `KeychainSecretStore`, enforces strict URL/HTML/10 MiB guardrails, and lets
/// `TTSCoordinator` smoothly fall back to `AppleTTSProvider` on any failure.
final class OpenAICompatibleTTSProvider: TTSProvider, @unchecked Sendable {
    static let providerID = "openai_compatible_tts"

    /// Maximum accepted synthesized audio response size (10 MiB).
    static let maxAudioBytes: Int = 10 * 1024 * 1024

    /// Default per-request timeout (seconds) with matching URLSession resource ceiling.
    static let defaultTimeoutSeconds: TimeInterval = 25

    static let defaultURLSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = defaultTimeoutSeconds
        config.timeoutIntervalForResource = defaultTimeoutSeconds + 5
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    let id = providerID
    let displayName = String(localized: "自定义 OpenAI 兼容 TTS")
    let iconSystemName = "waveform.badge.mic"
    let isAvailable = true

    private let session: URLSession
    private let secretStore: KeychainSecretStore
    private let apiKeyAccount: String
    private let audioPlayerFactory: @Sendable () -> any TTSAudioPlayer
    private let baseURLProvider: (@MainActor () -> String)?
    private let modelProvider: (@MainActor () -> String)?
    private let voiceProvider: (@MainActor () -> String)?
    private let timeoutSeconds: TimeInterval

    @MainActor private var activePlayer: (any TTSAudioPlayer)?
    @MainActor private var inFlightTask: Task<Data, Error>?
    @MainActor private var speakToken: UInt64 = 0

    init(
        session: URLSession = OpenAICompatibleTTSProvider.defaultURLSession,
        secretStore: KeychainSecretStore = .shared,
        apiKeyAccount: String = KeychainSecretStore.openAITTSAPIKeyAccount,
        audioPlayerFactory: @escaping @Sendable () -> any TTSAudioPlayer = { AVFoundationTTSAudioPlayer() },
        baseURLProvider: (@MainActor () -> String)? = nil,
        modelProvider: (@MainActor () -> String)? = nil,
        voiceProvider: (@MainActor () -> String)? = nil,
        timeoutSeconds: TimeInterval = OpenAICompatibleTTSProvider.defaultTimeoutSeconds
    ) {
        self.session = session
        self.secretStore = secretStore
        self.apiKeyAccount = apiKeyAccount
        self.audioPlayerFactory = audioPlayerFactory
        self.baseURLProvider = baseURLProvider
        self.modelProvider = modelProvider
        self.voiceProvider = voiceProvider
        self.timeoutSeconds = timeoutSeconds
    }

    @MainActor var isConfigured: Bool {
        let rawBaseURL = baseURLProvider?() ?? Defaults[.ttsOpenAIBaseURL]
        return Self.resolvedSpeechURL(from: rawBaseURL) != nil
    }

    // MARK: - URL Validation & Normalization

    /// Validates and normalizes an OpenAI-compatible TTS endpoint into `POST .../audio/speech`.
    /// Accepts public HTTPS and LAN/Tailscale HTTP URLs; strictly rejects non-HTTP(S) schemes,
    /// empty hosts, raw control characters (`\r`, `\n`, `\0`, etc.), and percent-encoded control bytes.
    static func resolvedSpeechURL(from rawBaseURL: String) -> URL? {
        guard let validated = validatedBaseComponents(from: rawBaseURL) else { return nil }
        var components = validated.components
        components.path = validated.apiRootPath + "/audio/speech"
        return components.url
    }

    /// Normalizes the TTS gateway Base URL into `GET .../models` using the same strict URL guardrails.
    static func resolvedModelsURL(from rawBaseURL: String) -> URL? {
        guard let validated = validatedBaseComponents(from: rawBaseURL) else { return nil }
        var components = validated.components
        components.path = validated.apiRootPath + "/models"
        return components.url
    }

    /// Prioritized candidate endpoints for discovering gateway-supported TTS voices:
    /// 1. `GET <apiRoot>/audio/voices` (OpenAI-Edge-TTS / Kokoro-FastAPI / Audio8 / Speaches)
    /// 2. `GET <apiRoot>/voices` (Custom wrappers / CosyVoice / Fish / ElevenLabs-style proxies)
    static func resolvedVoiceDiscoveryURLs(from rawBaseURL: String) -> [URL] {
        guard let validated = validatedBaseComponents(from: rawBaseURL) else { return [] }
        let suffixes = ["/audio/voices", "/voices"]
        var urls: [URL] = []
        for suffix in suffixes {
            var components = validated.components
            components.path = validated.apiRootPath + suffix
            if let url = components.url, !urls.contains(url) {
                urls.append(url)
            }
        }
        return urls
    }

    private static func validatedBaseComponents(
        from rawBaseURL: String
    ) -> (components: URLComponents, apiRootPath: String)? {
        // Reject any control character (CR/LF/NUL/TAB/DEL/C0/C1) BEFORE trimming whitespace.
        if rawBaseURL.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }

        let trimmed = rawBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty else { return nil }

        // Reject internal whitespace (spaces, tabs, Unicode separators).
        if trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return nil
        }

        // Reject percent-encoded control bytes (%00-%1F, %7F).
        let lower = trimmed.lowercased()
        let bytes = Array(lower.utf8)
        for index in bytes.indices where bytes[index] == UInt8(ascii: "%") {
            guard index + 2 < bytes.count,
                  let hi = hexValue(bytes[index + 1]),
                  let lo = hexValue(bytes[index + 2])
            else { continue }
            let decoded = (hi << 4) | lo
            if decoded < 0x20 || decoded == 0x7F {
                return nil
            }
        }

        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil
        else {
            return nil
        }

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }

        let lowerPath = path.lowercased()
        let apiRootPath: String
        if lowerPath.hasSuffix("/audio/speech") {
            apiRootPath = String(path.dropLast("/audio/speech".count))
        } else if lowerPath.hasSuffix("/v1") {
            apiRootPath = path
        } else if path.isEmpty {
            apiRootPath = "/v1"
        } else {
            apiRootPath = path + "/v1"
        }

        return (components, apiRootPath)
    }

    // MARK: - Discovery Classification & Parsing

    /// Maximum accepted metadata JSON size during gateway discovery (2 MiB).
    static let maxDiscoveryBytes: Int = 2 * 1024 * 1024

    /// Maximum items kept in discovery lists to keep SwiftUI Menus/Popovers responsive.
    static let maxDiscoveryItems: Int = 500

    /// Heuristic identifying TTS/speech synthesis model IDs inside a mixed LLM+TTS gateway `/models` list.
    static func isLikelyTTSModel(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        let nonTTSTokens = ["whisper", "transcrib", "stt", "asr", "embed", "moderation", "dall-e", "rerank"]
        if nonTTSTokens.contains(where: { lower.contains($0) }) {
            return false
        }
        let ttsTokens = [
            "tts", "speech", "voice", "kokoro", "cosyvoice", "fish-speech", "fishaudio",
            "edge-tts", "edgetts", "bark", "xtts", "chatterbox", "sovits", "orpheus",
            "melotts", "sambert", "audio8", "audio-preview", "minimax-speech",
        ]
        return ttsTokens.contains(where: { lower.contains($0) })
    }

    /// Parses OpenAI-style and custom gateway `/models` responses into deduplicated, sorted model IDs.
    static func parseModelsResponse(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rawIDs: [String] = []

        if let dict = root as? [String: Any] {
            if let list = dict["data"] as? [Any] {
                rawIDs.append(contentsOf: extractModelIDs(from: list))
            } else if let list = dict["models"] as? [Any] {
                rawIDs.append(contentsOf: extractModelIDs(from: list))
            }
        } else if let list = root as? [Any] {
            rawIDs.append(contentsOf: extractModelIDs(from: list))
        }

        var seen = Set<String>()
        var unique: [String] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            unique.append(trimmed)
            if unique.count >= maxDiscoveryItems { break }
        }
        return unique.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func extractModelIDs(from array: [Any]) -> [String] {
        array.compactMap { item in
            if let str = item as? String {
                return str
            }
            if let dict = item as? [String: Any] {
                for key in ["id", "model", "name"] {
                    if let val = dict[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return val
                    }
                }
            }
            return nil
        }
    }

    /// Parses common OpenAI-compatible TTS `/audio/voices` and `/voices` payloads into structured voice options.
    /// Supports string arrays, object arrays (`id`/`voice_id`/`short_name`/`ShortName`/`name`/`FriendlyName`),
    /// and dictionary maps (`{"yunxi": "zh-CN-YunxiNeural"}` or `{"yunxi": {"name": "..."}}`).
    static func parseVoicesResponse(_ data: Data) -> [OpenAITTSVoiceOption] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var parsed: [OpenAITTSVoiceOption] = []

        if let dict = root as? [String: Any] {
            if let list = dict["voices"] as? [Any] {
                parsed.append(contentsOf: extractVoiceOptions(from: list))
            } else if let map = dict["voices"] as? [String: Any] {
                parsed.append(contentsOf: extractVoiceOptions(fromMap: map))
            } else if let list = dict["data"] as? [Any] {
                parsed.append(contentsOf: extractVoiceOptions(from: list))
            } else if let map = dict["data"] as? [String: Any] {
                parsed.append(contentsOf: extractVoiceOptions(fromMap: map))
            } else if let list = dict["items"] as? [Any] {
                parsed.append(contentsOf: extractVoiceOptions(from: list))
            }
        } else if let list = root as? [Any] {
            parsed.append(contentsOf: extractVoiceOptions(from: list))
        }

        var seen = Set<String>()
        var unique: [OpenAITTSVoiceOption] = []
        for option in parsed {
            let trimmedID = option.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, seen.insert(trimmedID).inserted else { continue }
            unique.append(
                OpenAITTSVoiceOption(
                    id: trimmedID,
                    displayName: option.displayName,
                    detail: option.detail,
                    isFromGateway: true
                )
            )
            if unique.count >= maxDiscoveryItems { break }
        }
        return unique
    }

    private static func extractVoiceOptions(from array: [Any]) -> [OpenAITTSVoiceOption] {
        array.compactMap { item in
            if let str = item as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return OpenAITTSVoiceOption(id: trimmed, isFromGateway: true)
            }
            if let dict = item as? [String: Any] {
                return extractVoiceOption(fromDict: dict, fallbackID: nil)
            }
            return nil
        }
    }

    private static func extractVoiceOptions(fromMap map: [String: Any]) -> [OpenAITTSVoiceOption] {
        let sortedKeys = map.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return sortedKeys.compactMap { key in
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { return nil }
            let value = map[key]
            if let str = value as? String {
                let trimmedVal = str.trimmingCharacters(in: .whitespacesAndNewlines)
                return OpenAITTSVoiceOption(
                    id: trimmedKey,
                    displayName: trimmedKey,
                    detail: trimmedVal.isEmpty || trimmedVal == trimmedKey ? nil : trimmedVal,
                    isFromGateway: true
                )
            }
            if let dict = value as? [String: Any] {
                return extractVoiceOption(fromDict: dict, fallbackID: trimmedKey)
            }
            return OpenAITTSVoiceOption(id: trimmedKey, isFromGateway: true)
        }
    }

    private static func extractVoiceOption(fromDict dict: [String: Any], fallbackID: String?) -> OpenAITTSVoiceOption? {
        let idKeys = ["id", "voice_id", "voice", "short_name", "ShortName", "name", "Name"]
        let resolvedID = firstNonEmptyString(in: dict, keys: idKeys) ?? fallbackID
        guard let id = resolvedID, !id.isEmpty else { return nil }

        let nameKeys = ["display_name", "displayName", "friendly_name", "FriendlyName", "name", "Name", "label"]
        let displayName = firstNonEmptyString(in: dict, keys: nameKeys) ?? id

        var detailParts: [String] = []
        if let locale = firstNonEmptyString(in: dict, keys: ["locale", "Locale", "language", "lang"]) {
            detailParts.append(locale)
        }
        if let gender = firstNonEmptyString(in: dict, keys: ["gender", "Gender"]) {
            detailParts.append(gender)
        }
        if let desc = firstNonEmptyString(in: dict, keys: ["description", "style", "model"]) {
            if !detailParts.contains(desc) {
                detailParts.append(desc)
            }
        }
        let detail = detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")

        return OpenAITTSVoiceOption(
            id: id,
            displayName: displayName,
            detail: detail,
            isFromGateway: true
        )
    }

    private static func firstNonEmptyString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = dict[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        default: nil
        }
    }

    // MARK: - Request & Response Validation

    static func buildRequest(
        baseURL: String,
        model: String,
        voice: String,
        text: String,
        rate: Float,
        apiKey: String,
        timeout: TimeInterval = defaultTimeoutSeconds
    ) throws -> URLRequest {
        guard let url = resolvedSpeechURL(from: baseURL) else {
            throw TTSError.networkError(String(localized: "Invalid TTS Base URL (only http/https supported)."))
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedSpeed = min(max(Double(rate), 0.25), 4.0)

        let payload: [String: Any] = [
            "model": resolvedModel.isEmpty ? "tts-1" : resolvedModel,
            "input": text,
            "voice": resolvedVoice.isEmpty ? "alloy" : resolvedVoice,
            "speed": clampedSpeed,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/*, application/octet-stream", forHTTPHeaderField: "Accept")

        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey), !normalizedKey.isEmpty {
            request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    /// Validates an HTTP audio response:
    /// - Non-2xx: bounds error body to 2 KiB and redacts secrets (`SensitiveContentGuard` + active key)
    /// - Hard 10 MiB payload ceiling
    /// - Rejects `text/html` Content-Type or HTML document payloads on HTTP 200
    static func validateAudioResponse(
        data: Data,
        response: URLResponse,
        redactingAPIKey apiKey: String = ""
    ) throws -> Data {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSError.networkError(String(localized: "Invalid HTTP response."))
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw makeHTTPError(statusCode: httpResponse.statusCode, data: data, redactingAPIKey: apiKey)
        }

        if httpResponse.expectedContentLength > Int64(maxAudioBytes) || data.count > maxAudioBytes {
            throw TTSError.networkError(String(localized: "TTS audio payload exceeded 10 MiB limit."))
        }

        guard !data.isEmpty else {
            throw TTSError.networkError(String(localized: "TTS server returned empty audio data."))
        }

        if isHTMLContentType(httpResponse.value(forHTTPHeaderField: "Content-Type")) {
            throw TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))
        }

        if looksLikeHTMLPayload(data) {
            throw TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))
        }

        return data
    }

    static func makeHTTPError(statusCode: Int, data: Data, redactingAPIKey apiKey: String) -> TTSError {
        let bounded = data.prefix(2_048)
        var rawBody = String(decoding: bounded, as: UTF8.self)
        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey), !normalizedKey.isEmpty {
            rawBody = rawBody.replacingOccurrences(of: normalizedKey, with: "[REDACTED]")
        }
        let sanitized = TranslationError.sanitizedErrorMessage(rawBody, maxLength: 160)
        let detail = sanitized.isEmpty ? "HTTP \(statusCode)" : "HTTP \(statusCode): \(sanitized)"
        return .networkError(detail)
    }

    static func isHTMLContentType(_ contentType: String?) -> Bool {
        guard let lower = contentType?.lowercased() else { return false }
        return lower.contains("text/html") || lower.contains("application/xhtml+xml")
    }

    static func looksLikeHTMLPayload(_ data: Data) -> Bool {
        let prefixBytes = data.prefix(512)
        guard !prefixBytes.isEmpty else { return false }
        var decoded = String(decoding: prefixBytes, as: UTF8.self)
        while decoded.hasPrefix("\u{FEFF}") {
            decoded.removeFirst()
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("<!doctype html")
            || trimmed.hasPrefix("<html")
            || trimmed.hasPrefix("<head")
            || trimmed.hasPrefix("<body")
        {
            return true
        }
        if trimmed.hasPrefix("<?xml"),
           trimmed.contains("<html") || trimmed.contains("xhtml")
        {
            return true
        }
        return false
    }

    /// Streams response chunks incrementally via `URLSessionDataTask` + per-task delegate so:
    /// - Responses declaring `Content-Length > 10 MiB` or `text/html` / `application/xhtml+xml` abort before body download
    /// - Chunked / unknown-length responses exceeding 10 MiB cancel mid-stream without buffering into memory
    /// - Non-2xx error bodies cap at 2 KiB and cancel immediately
    /// - Outer Task cancellation immediately cancels the underlying `URLSessionDataTask`
    static func fetchBoundedAudioData(
        request: URLRequest,
        session: URLSession,
        redactingAPIKey apiKey: String
    ) async throws -> Data {
        let delegate = StreamingAudioFetchDelegate(
            maxAudioBytes: maxAudioBytes,
            maxErrorBytes: 2_048,
            redactingAPIKey: apiKey
        )
        let dataTask = session.dataTask(with: request)
        dataTask.delegate = delegate

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                if delegate.attach(continuation: cont) {
                    if Task.isCancelled {
                        delegate.cancelByCaller()
                        dataTask.cancel()
                    } else {
                        dataTask.resume()
                    }
                }
            }
        } onCancel: {
            delegate.cancelByCaller()
            dataTask.cancel()
        }
    }

    // MARK: - Playback Execution

    @MainActor func speak(
        _ text: String,
        language _: String,
        accent _: TTSAccent,
        rate: Float
    ) async throws {
        stop()
        let token = speakToken

        let baseURL = baseURLProvider?() ?? Defaults[.ttsOpenAIBaseURL]
        let model = modelProvider?() ?? Defaults[.ttsOpenAIModel]
        let voice = voiceProvider?() ?? Defaults[.ttsOpenAIVoice]
        let apiKey = secretStore.secret(forKey: apiKeyAccount)

        let request = try Self.buildRequest(
            baseURL: baseURL,
            model: model,
            voice: voice,
            text: text,
            rate: rate,
            apiKey: apiKey,
            timeout: timeoutSeconds
        )

        let fetchSession = session
        let hardTimeout = timeoutSeconds
        let fetchTask = Task<Data, Error> {
            try await runWithHardTimeout(.seconds(hardTimeout)) {
                try await Self.fetchBoundedAudioData(
                    request: request,
                    session: fetchSession,
                    redactingAPIKey: apiKey
                )
            }
        }
        inFlightTask = fetchTask

        let audioData: Data
        do {
            audioData = try await withTaskCancellationHandler {
                try await fetchTask.value
            } onCancel: {
                fetchTask.cancel()
            }
            if speakToken == token {
                inFlightTask = nil
            }
        } catch {
            if speakToken == token {
                inFlightTask = nil
            }
            throw error
        }

        try Task.checkCancellation()
        guard speakToken == token else {
            throw CancellationError()
        }

        let player = audioPlayerFactory()
        activePlayer = player
        defer {
            if speakToken == token, activePlayer === player {
                activePlayer = nil
            }
        }
        try await withTaskCancellationHandler {
            try await player.play(data: audioData)
        } onCancel: {
            Task { @MainActor in
                player.stop()
            }
        }
    }

    @MainActor func stop() {
        speakToken &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
        activePlayer?.stop()
        activePlayer = nil
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(OpenAICompatibleTTSSettingsView(secretStore: secretStore, apiKeyAccount: apiKeyAccount))
    }
}

// MARK: - Streaming Bounded Audio Fetch Delegate (OOM Guard)

private final class StreamingAudioFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxAudioBytes: Int
    private let maxErrorBytes: Int
    private let redactingAPIKey: String

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var pendingResult: Result<Data, Error>?
    private var httpResponse: HTTPURLResponse?
    private var buffer = Data()
    private var finished = false
    private var cancelledByCaller = false
    private var checkedHTMLPrefix = false

    init(maxAudioBytes: Int, maxErrorBytes: Int, redactingAPIKey: String) {
        self.maxAudioBytes = maxAudioBytes
        self.maxErrorBytes = maxErrorBytes
        self.redactingAPIKey = redactingAPIKey
    }

    func attach(continuation cont: CheckedContinuation<Data, Error>) -> Bool {
        lock.lock()
        if let result = pendingResult {
            pendingResult = nil
            finished = true
            lock.unlock()
            cont.resume(with: result)
            return false
        }
        if cancelledByCaller {
            finished = true
            lock.unlock()
            cont.resume(throwing: CancellationError())
            return false
        }
        self.continuation = cont
        lock.unlock()
        return true
    }

    func cancelByCaller() {
        lock.lock()
        cancelledByCaller = true
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        if cont == nil {
            pendingResult = .failure(CancellationError())
        }
        lock.unlock()
        cont?.resume(throwing: CancellationError())
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(with: .failure(TTSError.networkError(String(localized: "Invalid HTTP response."))))
            return
        }

        lock.lock()
        let alreadyFinished = finished
        self.httpResponse = http
        lock.unlock()

        if alreadyFinished {
            completionHandler(.cancel)
            return
        }

        if (200...299).contains(http.statusCode) {
            if OpenAICompatibleTTSProvider.isHTMLContentType(http.value(forHTTPHeaderField: "Content-Type")) {
                completionHandler(.cancel)
                finish(with: .failure(TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))))
                return
            }
            if http.expectedContentLength > Int64(maxAudioBytes) {
                completionHandler(.cancel)
                finish(with: .failure(TTSError.networkError(String(localized: "TTS audio payload exceeded 10 MiB limit."))))
                return
            }
        }

        completionHandler(.allow)
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }

        let statusCode = httpResponse?.statusCode ?? 0
        let isSuccess = (200...299).contains(statusCode)

        if isSuccess {
            if buffer.count + data.count > maxAudioBytes {
                lock.unlock()
                dataTask.cancel()
                finish(with: .failure(TTSError.networkError(String(localized: "TTS audio payload exceeded 10 MiB limit."))))
                return
            }
            buffer.append(data)
            if !checkedHTMLPrefix, buffer.count >= 16 {
                checkedHTMLPrefix = true
                let prefixCopy = Data(buffer.prefix(512))
                if OpenAICompatibleTTSProvider.looksLikeHTMLPayload(prefixCopy) {
                    lock.unlock()
                    dataTask.cancel()
                    finish(with: .failure(TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))))
                    return
                }
            }
            lock.unlock()
        } else {
            let remaining = maxErrorBytes - buffer.count
            if remaining > 0 {
                buffer.append(data.prefix(remaining))
            }
            let reachedLimit = buffer.count >= maxErrorBytes
            let snapshot = reachedLimit ? buffer : Data()
            lock.unlock()

            if reachedLimit {
                dataTask.cancel()
                let err = OpenAICompatibleTTSProvider.makeHTTPError(
                    statusCode: statusCode,
                    data: snapshot,
                    redactingAPIKey: redactingAPIKey
                )
                finish(with: .failure(err))
            }
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let wasCancelled = cancelledByCaller
        let response = httpResponse
        let data = buffer
        lock.unlock()

        if let error {
            if wasCancelled {
                finish(with: .failure(CancellationError()))
            } else {
                finish(with: .failure(error))
            }
            return
        }

        guard let response else {
            finish(with: .failure(TTSError.networkError(String(localized: "Invalid HTTP response."))))
            return
        }

        do {
            let valid = try OpenAICompatibleTTSProvider.validateAudioResponse(
                data: data,
                response: response,
                redactingAPIKey: redactingAPIKey
            )
            finish(with: .success(valid))
        } catch {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<Data, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        if cont == nil {
            pendingResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }
}

// MARK: - Gateway Capability Discovery Manager

/// Discovers available TTS models (`GET .../models`) and voices (`GET .../audio/voices` → fallback `GET .../voices`)
/// from an OpenAI-compatible TTS gateway with bounded 2 MiB JSON streaming, HTML rejection, secret redaction,
/// hard timeouts, and single-flight cancellation.
@MainActor @Observable
final class OpenAITTSDiscoveryManager {
    private let session: URLSession
    private let timeout: Duration

    private var discoveryTask: Task<Void, Never>?
    private var discoveryToken: UInt64 = 0
    private var activeDiscoveryBaseURL: String?

    var isDiscovering = false
    var discoveredTTSModels: [String] = []
    var discoveredAllModels: [String] = []
    var discoveredVoices: [OpenAITTSVoiceOption] = []
    var statusMessage: String?
    var statusIsError = false
    var lastDiscoveredBaseURL: String?

    init(
        session: URLSession = connectionCheckURLSession,
        timeout: Duration = .seconds(12)
    ) {
        self.session = session
        self.timeout = timeout
    }

    /// Synchronously registers and starts a single-flight discovery task on the MainActor so immediate
    /// `cancel()` / `clear()` / `clearIfBaseURLChanged(_:)` calls always see the active token and URL.
    @discardableResult
    func startDiscovery(
        baseURL: String,
        apiKey: String,
        silent: Bool = false,
        onAutoFillIfEmpty: (@MainActor (_ suggestedModel: String?, _ suggestedVoice: String?) -> Void)? = nil
    ) -> Task<Void, Never>? {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryToken &+= 1
        let token = discoveryToken

        guard let modelsURL = OpenAICompatibleTTSProvider.resolvedModelsURL(from: baseURL) else {
            activeDiscoveryBaseURL = nil
            isDiscovering = false
            if !silent {
                statusMessage = String(localized: "请输入有效的 http / https Base URL")
                statusIsError = true
            }
            return nil
        }
        let voiceURLs = OpenAICompatibleTTSProvider.resolvedVoiceDiscoveryURLs(from: baseURL)
        let normalizedKey = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        isDiscovering = true
        activeDiscoveryBaseURL = normalizedKey
        if !silent {
            statusMessage = nil
            statusIsError = false
        }

        let fetchSession = session
        let hardTimeout = timeout

        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.discoveryToken == token {
                    self.isDiscovering = false
                    self.discoveryTask = nil
                    self.activeDiscoveryBaseURL = nil
                }
            }
            guard !Task.isCancelled, self?.discoveryToken == token else { return }

            do {
                let outcome = try await runWithHardTimeout(hardTimeout) {
                    async let modelsFetch = Self.fetchJSON(url: modelsURL, apiKey: apiKey, session: fetchSession)
                    async let voicesFetch = Self.fetchFirstSupportedVoices(urls: voiceURLs, apiKey: apiKey, session: fetchSession)
                    return await (modelsFetch, voicesFetch)
                }

                try Task.checkCancellation()
                guard let self, self.discoveryToken == token else { return }

                let (modelsResult, voicesResult) = outcome

                var parsedAllModels: [String] = []
                var modelsHTTPCode: Int?
                var modelsErrorText: String?

                switch modelsResult {
                case let .ok(data):
                    parsedAllModels = OpenAICompatibleTTSProvider.parseModelsResponse(data)
                case let .httpError(code, message):
                    modelsHTTPCode = code
                    modelsErrorText = message
                case let .transportError(message):
                    modelsErrorText = message
                }

                var parsedVoices: [OpenAITTSVoiceOption] = []
                var voicesHTTPCode: Int?
                var voicesErrorText: String?

                switch voicesResult {
                case let .ok(data):
                    parsedVoices = OpenAICompatibleTTSProvider.parseVoicesResponse(data)
                case let .httpError(code, message):
                    voicesHTTPCode = code
                    voicesErrorText = message
                case let .transportError(message):
                    voicesErrorText = message
                }

                let ttsModels = parsedAllModels.filter { OpenAICompatibleTTSProvider.isLikelyTTSModel($0) }
                let hasModels = !parsedAllModels.isEmpty
                let hasVoices = !parsedVoices.isEmpty

                if hasModels || hasVoices {
                    self.discoveredAllModels = parsedAllModels
                    self.discoveredTTSModels = ttsModels.isEmpty ? parsedAllModels : ttsModels
                    self.discoveredVoices = parsedVoices
                    self.lastDiscoveredBaseURL = normalizedKey
                    self.statusIsError = false

                    let modelCount = self.discoveredTTSModels.count
                    let totalModelCount = parsedAllModels.count
                    if hasModels && hasVoices {
                        if totalModelCount > modelCount {
                            self.statusMessage = String(localized: "已拉取 \(modelCount) 个语音模型（共 \(totalModelCount) 个）、\(parsedVoices.count) 个音色")
                        } else {
                            self.statusMessage = String(localized: "已拉取 \(totalModelCount) 个模型、\(parsedVoices.count) 个音色")
                        }
                    } else if hasModels {
                        if totalModelCount > modelCount {
                            self.statusMessage = String(localized: "已拉取 \(modelCount) 个语音模型（共 \(totalModelCount) 个）；网关未开放音色接口，已提供推荐音色")
                        } else {
                            self.statusMessage = String(localized: "已拉取 \(totalModelCount) 个模型；网关未开放音色接口，已提供推荐音色")
                        }
                    } else {
                        self.statusMessage = String(localized: "已拉取 \(parsedVoices.count) 个音色；网关未开放模型列表，请从预设选择或手动填写")
                    }

                    onAutoFillIfEmpty?(self.discoveredTTSModels.first, parsedVoices.first?.id)
                    return
                }

                // Neither endpoint yielded items — classify auth vs unsupported vs transport error
                if let authCode = [modelsHTTPCode, voicesHTTPCode].compactMap({ $0 }).first(where: { $0 == 401 || $0 == 403 }) {
                    if !silent {
                        self.statusMessage = String(localized: "鉴权失败（HTTP \(authCode)）：请填写有效的 API Key / Token 后重试")
                        self.statusIsError = true
                    }
                    return
                }

                let unsupportedCodes: Set<Int> = [404, 405, 501]
                let modelsUnsupportedOrEmpty = (modelsHTTPCode.map { unsupportedCodes.contains($0) } ?? false)
                    || (modelsErrorText == nil && parsedAllModels.isEmpty)
                let voicesUnsupportedOrEmpty = (voicesHTTPCode.map { unsupportedCodes.contains($0) } ?? false)
                    || (voicesErrorText == nil && parsedVoices.isEmpty)
                    || voiceURLs.isEmpty
                if modelsUnsupportedOrEmpty && voicesUnsupportedOrEmpty {
                    self.lastDiscoveredBaseURL = normalizedKey
                    if !silent {
                        self.statusMessage = String(localized: "该网关未开放模型/音色查询接口，可直接选用预设或手动填写后点击「Play Test」试听")
                        self.statusIsError = false
                    }
                    return
                }

                if !silent {
                    let detail = modelsErrorText ?? voicesErrorText ?? String(localized: "网关未返回可用模型或音色")
                    self.statusMessage = detail
                    self.statusIsError = true
                }
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard let self, self.discoveryToken == token else { return }
                if !silent {
                    let redacted = SensitiveContentGuard.redactSensitiveSecrets(
                        in: ProviderEndpointURL.formatConnectionError(error, targetURL: modelsURL)
                    )
                    self.statusMessage = redacted
                    self.statusIsError = true
                }
            }
        }

        discoveryTask = task
        return task
    }

    func discover(
        baseURL: String,
        apiKey: String,
        silent: Bool = false,
        onAutoFillIfEmpty: (@MainActor (_ suggestedModel: String?, _ suggestedVoice: String?) -> Void)? = nil
    ) async {
        guard let task = startDiscovery(
            baseURL: baseURL,
            apiKey: apiKey,
            silent: silent,
            onAutoFillIfEmpty: onAutoFillIfEmpty
        ) else {
            return
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func cancel() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryToken &+= 1
        activeDiscoveryBaseURL = nil
        isDiscovering = false
    }

    func clear() {
        cancel()
        discoveredTTSModels = []
        discoveredAllModels = []
        discoveredVoices = []
        statusMessage = nil
        statusIsError = false
        lastDiscoveredBaseURL = nil
    }

    /// Clears stale discovery results when `baseURL` changes to a different endpoint,
    /// without cancelling an in-flight discovery already targeting `newBaseURL`.
    func clearIfBaseURLChanged(_ newBaseURL: String) {
        let normalized = newBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeDiscoveryBaseURL == normalized || lastDiscoveredBaseURL == normalized {
            return
        }
        clear()
    }

    // MARK: - Bounded JSON Fetch Helpers

    private enum DiscoveryHTTPOutcome: Sendable {
        case ok(Data)
        case httpError(statusCode: Int, message: String)
        case transportError(String)
    }

    private nonisolated static func fetchFirstSupportedVoices(
        urls: [URL],
        apiKey: String,
        session: URLSession
    ) async -> DiscoveryHTTPOutcome {
        guard !urls.isEmpty else {
            return .httpError(statusCode: 404, message: "HTTP 404")
        }
        var lastOutcome: DiscoveryHTTPOutcome = .httpError(statusCode: 404, message: "HTTP 404")
        for url in urls {
            if Task.isCancelled {
                return .transportError("Cancelled")
            }
            let outcome = await fetchJSON(url: url, apiKey: apiKey, session: session)
            switch outcome {
            case let .ok(data):
                if !OpenAICompatibleTTSProvider.parseVoicesResponse(data).isEmpty {
                    return .ok(data)
                }
                lastOutcome = .ok(data)
            case let .httpError(code, _):
                lastOutcome = outcome
                if code == 401 || code == 403 {
                    return outcome
                }
            case .transportError:
                lastOutcome = outcome
            }
        }
        return lastOutcome
    }

    private nonisolated static func fetchJSON(
        url: URL,
        apiKey: String,
        session: URLSession
    ) async -> DiscoveryHTTPOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey), !normalizedKey.isEmpty {
            request.setValue("Bearer \(normalizedKey)", forHTTPHeaderField: "Authorization")
        }

        let delegate = BoundedDiscoveryFetchDelegate(
            maxBytes: OpenAICompatibleTTSProvider.maxDiscoveryBytes,
            maxErrorBytes: 2_048,
            redactingAPIKey: apiKey
        )
        let dataTask = session.dataTask(with: request)
        dataTask.delegate = delegate

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<DiscoveryHTTPOutcome, Never>) in
                if delegate.attach(continuation: cont) {
                    if Task.isCancelled {
                        delegate.cancelByCaller()
                        dataTask.cancel()
                    } else {
                        dataTask.resume()
                    }
                }
            }
        } onCancel: {
            delegate.cancelByCaller()
            dataTask.cancel()
        }
    }

    private final class BoundedDiscoveryFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let maxBytes: Int
        private let maxErrorBytes: Int
        private let redactingAPIKey: String

        private let lock = NSLock()
        private var continuation: CheckedContinuation<DiscoveryHTTPOutcome, Never>?
        private var pendingResult: DiscoveryHTTPOutcome?
        private var httpResponse: HTTPURLResponse?
        private var buffer = Data()
        private var finished = false
        private var cancelledByCaller = false

        init(maxBytes: Int, maxErrorBytes: Int, redactingAPIKey: String) {
            self.maxBytes = maxBytes
            self.maxErrorBytes = maxErrorBytes
            self.redactingAPIKey = redactingAPIKey
        }

        func attach(continuation cont: CheckedContinuation<DiscoveryHTTPOutcome, Never>) -> Bool {
            lock.lock()
            if let result = pendingResult {
                pendingResult = nil
                finished = true
                lock.unlock()
                cont.resume(returning: result)
                return false
            }
            if cancelledByCaller {
                finished = true
                lock.unlock()
                cont.resume(returning: .transportError("Cancelled"))
                return false
            }
            self.continuation = cont
            lock.unlock()
            return true
        }

        func cancelByCaller() {
            lock.lock()
            cancelledByCaller = true
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            if cont == nil {
                pendingResult = .transportError("Cancelled")
            }
            lock.unlock()
            cont?.resume(returning: .transportError("Cancelled"))
        }

        func urlSession(
            _: URLSession,
            dataTask _: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                finish(with: .transportError(String(localized: "无效的 HTTP 响应")))
                return
            }
            lock.lock()
            let alreadyFinished = finished
            self.httpResponse = http
            lock.unlock()

            if alreadyFinished {
                completionHandler(.cancel)
                return
            }
            if (200...299).contains(http.statusCode) {
                if OpenAICompatibleTTSProvider.isHTMLContentType(http.value(forHTTPHeaderField: "Content-Type")) {
                    completionHandler(.cancel)
                    finish(with: .transportError(String(localized: "网关返回了 HTML 页面而非 JSON 列表")))
                    return
                }
                if http.expectedContentLength > Int64(maxBytes) {
                    completionHandler(.cancel)
                    finish(with: .transportError(String(localized: "网关返回列表超过 2 MiB 安全上限")))
                    return
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            let statusCode = httpResponse?.statusCode ?? 0
            let isSuccess = (200...299).contains(statusCode)
            if isSuccess {
                if buffer.count + data.count > maxBytes {
                    lock.unlock()
                    dataTask.cancel()
                    finish(with: .transportError(String(localized: "网关返回列表超过 2 MiB 安全上限")))
                    return
                }
                buffer.append(data)
                lock.unlock()
            } else {
                let remaining = maxErrorBytes - buffer.count
                if remaining > 0 {
                    buffer.append(data.prefix(remaining))
                }
                let reachedLimit = buffer.count >= maxErrorBytes
                let snapshot = reachedLimit ? buffer : Data()
                lock.unlock()
                if reachedLimit {
                    dataTask.cancel()
                    let err = OpenAICompatibleTTSProvider.makeHTTPError(
                        statusCode: statusCode,
                        data: snapshot,
                        redactingAPIKey: redactingAPIKey
                    )
                    finish(with: .httpError(statusCode: statusCode, message: err.localizedDescription))
                }
            }
        }

        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            let response = httpResponse
            let data = buffer
            lock.unlock()

            if let error {
                var rawMessage = error.localizedDescription
                if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(redactingAPIKey), !normalizedKey.isEmpty {
                    rawMessage = rawMessage.replacingOccurrences(of: normalizedKey, with: "[REDACTED]")
                }
                let sanitized = TranslationError.sanitizedErrorMessage(rawMessage, maxLength: 160)
                finish(with: .transportError(sanitized.isEmpty ? String(localized: "网络请求失败") : sanitized))
                return
            }
            guard let response else {
                finish(with: .transportError(String(localized: "无效的 HTTP 响应")))
                return
            }
            guard (200...299).contains(response.statusCode) else {
                let err = OpenAICompatibleTTSProvider.makeHTTPError(
                    statusCode: response.statusCode,
                    data: data,
                    redactingAPIKey: redactingAPIKey
                )
                finish(with: .httpError(statusCode: response.statusCode, message: err.localizedDescription))
                return
            }
            if OpenAICompatibleTTSProvider.looksLikeHTMLPayload(data) {
                finish(with: .transportError(String(localized: "网关返回了 HTML 页面而非 JSON 列表")))
                return
            }
            finish(with: .ok(data))
        }

        private func finish(with result: DiscoveryHTTPOutcome) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            if cont == nil {
                pendingResult = result
            }
            lock.unlock()
            cont?.resume(returning: result)
        }
    }
}

// MARK: - Minimalist Light-Theme Settings View

struct OpenAICompatibleTTSSettingsView: View {
    let secretStore: KeychainSecretStore
    let apiKeyAccount: String
    let autoDiscoverOnAppear: Bool

    @Default(.ttsOpenAIBaseURL) private var baseURL
    @Default(.ttsOpenAIModel) private var model
    @Default(.ttsOpenAIVoice) private var voice

    @State private var discoveryManager: OpenAITTSDiscoveryManager
    @State private var apiKeyText: String = ""
    @State private var lastPersistedAPIKey: String = ""
    @State private var didLoadSecret = false
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @State private var showVoicePopover = false
    @FocusState private var isAPIKeyFocused: Bool

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    init(
        secretStore: KeychainSecretStore = .shared,
        apiKeyAccount: String = KeychainSecretStore.openAITTSAPIKeyAccount,
        discoverySession: URLSession = connectionCheckURLSession,
        autoDiscoverOnAppear: Bool? = nil
    ) {
        self.secretStore = secretStore
        self.apiKeyAccount = apiKeyAccount
        self.autoDiscoverOnAppear = autoDiscoverOnAppear ?? !Self.isRunningUnitTests
        self._discoveryManager = State(initialValue: OpenAITTSDiscoveryManager(session: discoverySession))
    }

    private var selectedPreset: OpenAITTSPreset {
        OpenAITTSPreset.matching(baseURL: baseURL)
    }

    private var resolvedEndpointPreview: URL? {
        OpenAICompatibleTTSProvider.resolvedSpeechURL(from: baseURL)
    }

    private var extraGatewayModels: [String] {
        let ttsSet = Set(discoveryManager.discoveredTTSModels)
        return discoveryManager.discoveredAllModels.filter { !ttsSet.contains($0) }
    }

    private var quickPickVoices: [OpenAITTSVoiceOption] {
        if !discoveryManager.discoveredVoices.isEmpty {
            return Array(discoveryManager.discoveredVoices.prefix(6))
        }
        return Array(selectedPreset.suggestedVoices.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // 1. Quick preset row (populates fields without locking)
            VStack(alignment: .leading, spacing: 5) {
                Text("快捷预设")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                HStack(spacing: 6) {
                    ForEach(OpenAITTSPreset.allCases) { preset in
                        let isSelected = selectedPreset == preset
                        Button {
                            applyPreset(preset)
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    isSelected ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                                            lineWidth: 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }

                Text(selectedPreset.guideDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsLightDivider()

            // 2. Base URL + Endpoint preview
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Base URL")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    if !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if resolvedEndpointPreview != nil {
                            PrivacyBadgeView(kind: PrivacyBadgeKind.forEndpointURL(baseURL))
                        } else {
                            Text("仅支持 http / https")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(LightThemeTokens.errorText)
                        }
                    }
                }
                TextField("https://gw.ause.cc/tts/v1 或 http://100.64.0.15:18090/v1", text: $baseURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()

                if let endpoint = resolvedEndpointPreview {
                    Text("合成接口：POST \(endpoint.absoluteString)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            // 3. API Key + One-click Gateway Capability Discovery
            VStack(alignment: .leading, spacing: 6) {
                Text("API Key / Token（安全存储于 Keychain）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                SecureField("Optional Bearer Token", text: $apiKeyText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isAPIKeyFocused)
                    .onSubmit { flushAPIKeyPersist() }
                    .onChange(of: apiKeyText) { _, _ in
                        scheduleAPIKeyPersist()
                    }
                    .onChange(of: isAPIKeyFocused) { _, focused in
                        if !focused { flushAPIKeyPersist() }
                    }

                HStack(spacing: 8) {
                    Button {
                        triggerDiscovery(silent: false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .medium))
                            Text("拉取模型与音色")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(
                            resolvedEndpointPreview == nil || discoveryManager.isDiscovering
                                ? LightThemeTokens.textTertiary
                                : LightThemeTokens.activePillText
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(LightThemeTokens.activePillBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(resolvedEndpointPreview == nil || discoveryManager.isDiscovering)

                    if discoveryManager.isDiscovering {
                        ProgressView()
                            .controlSize(.small)
                        Button {
                            discoveryManager.cancel()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(LightThemeTokens.textSecondary)
                        }
                        .buttonStyle(.borderless)
                        .help(String(localized: "取消拉取"))
                    } else if let status = discoveryManager.statusMessage {
                        HStack(spacing: 4) {
                            Image(systemName: discoveryManager.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11))
                            Text(status)
                                .font(.system(size: 11))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(discoveryManager.statusIsError ? LightThemeTokens.errorText : LightThemeTokens.toastCheckmark)
                    }
                }
            }

            SettingsLightDivider()

            // 4. Model & Voice (Input + Live Gateway Picker + Preset Fallback)
            HStack(alignment: .top, spacing: 10) {
                // Model column
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text("Model（模型）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer(minLength: 4)
                        if !discoveryManager.discoveredTTSModels.isEmpty {
                            Text("网关 \(discoveryManager.discoveredTTSModels.count)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.toastCheckmark)
                        }
                    }

                    HStack(spacing: 4) {
                        TextField("tts-1", text: $model)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()

                        Menu {
                            if !discoveryManager.discoveredTTSModels.isEmpty {
                                Section("网关语音模型") {
                                    ForEach(discoveryManager.discoveredTTSModels, id: \.self) { item in
                                        Button {
                                            model = item
                                        } label: {
                                            if model == item {
                                                Label(item, systemImage: "checkmark")
                                            } else {
                                                Text(item)
                                            }
                                        }
                                    }
                                }
                            }

                            if !extraGatewayModels.isEmpty {
                                Menu("网关其他模型 (\(extraGatewayModels.count))") {
                                    ForEach(extraGatewayModels, id: \.self) { item in
                                        Button(item) { model = item }
                                    }
                                }
                            }

                            Section("常用预设模型") {
                                ForEach(selectedPreset.suggestedModels, id: \.self) { presetModel in
                                    Button {
                                        model = presetModel
                                    } label: {
                                        if model == presetModel {
                                            Label(presetModel, systemImage: "checkmark")
                                        } else {
                                            Text(presetModel)
                                        }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(LightThemeTokens.activePillText)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help(String(localized: "从网关列表或常用预设中选择模型"))
                    }
                }

                // Voice column
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text("Voice（音色）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer(minLength: 4)
                        if !discoveryManager.discoveredVoices.isEmpty {
                            Text("网关 \(discoveryManager.discoveredVoices.count)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.toastCheckmark)
                        } else {
                            Text("预设 \(selectedPreset.suggestedVoices.count)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(LightThemeTokens.textTertiary)
                        }
                    }

                    HStack(spacing: 4) {
                        TextField("yunxi / zh_default / alloy", text: $voice)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()

                        Button {
                            showVoicePopover.toggle()
                        } label: {
                            Image(systemName: "list.bullet.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(LightThemeTokens.activePillText)
                        }
                        .buttonStyle(.borderless)
                        .help(String(localized: "搜索并选择可用音色"))
                        .popover(isPresented: $showVoicePopover, arrowEdge: .bottom) {
                            OpenAITTSVoicePickerPopover(
                                selectedVoice: $voice,
                                gatewayVoices: discoveryManager.discoveredVoices,
                                presetVoices: selectedPreset.suggestedVoices,
                                onSelect: { showVoicePopover = false }
                            )
                        }
                    }
                }
            }

            // Quick-pick voice chips (1-click switching from gateway or preset recommendations)
            if !quickPickVoices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(discoveryManager.discoveredVoices.isEmpty ? "推荐音色快捷填入" : "网关音色快捷填入")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textTertiary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(quickPickVoices) { option in
                                let isSelected = voice.trimmingCharacters(in: .whitespacesAndNewlines) == option.id
                                Button {
                                    voice = option.id
                                } label: {
                                    Text(option.chipLabel)
                                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(
                                            isSelected ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface,
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(
                                                    isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                                                    lineWidth: 1
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(option.detail ?? option.id)
                            }
                        }
                    }
                }
            }

            Text("支持公网 HTTPS 与局域网 / Tailscale HTTP；若网关超时、鉴权失败或返回非音频内容，将自动回退至 Apple 系统朗读。")
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            loadSecretIfNeeded()
            triggerSilentAutoDiscoveryIfEligible()
        }
        .onChange(of: baseURL) { _, newValue in
            discoveryManager.clearIfBaseURLChanged(newValue)
        }
        .onDisappear {
            flushAPIKeyPersist()
            discoveryManager.cancel()
        }
    }

    private func loadSecretIfNeeded() {
        let stored = secretStore.secret(forKey: apiKeyAccount)
        lastPersistedAPIKey = stored
        apiKeyText = stored
        didLoadSecret = true
    }

    private func scheduleAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        guard didLoadSecret, apiKeyText != lastPersistedAPIKey else { return }
        let pending = apiKeyText
        apiKeyPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, pending != lastPersistedAPIKey else { return }
            lastPersistedAPIKey = pending
            secretStore.setSecret(pending, forKey: apiKeyAccount)
        }
    }

    private func flushAPIKeyPersist() {
        apiKeyPersistTask?.cancel()
        apiKeyPersistTask = nil
        guard didLoadSecret, apiKeyText != lastPersistedAPIKey else { return }
        lastPersistedAPIKey = apiKeyText
        secretStore.setSecret(apiKeyText, forKey: apiKeyAccount)
    }

    private func triggerSilentAutoDiscoveryIfEligible() {
        guard autoDiscoverOnAppear,
              resolvedEndpointPreview != nil
        else { return }
        let normalizedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard discoveryManager.lastDiscoveredBaseURL != normalizedBase else { return }
        let hasKey = !apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isLocal = ProviderEndpointURL.isLocalOrPrivateNetwork(baseURL)
        guard hasKey || isLocal else { return }
        triggerDiscovery(silent: true)
    }

    private func triggerDiscovery(silent: Bool) {
        flushAPIKeyPersist()
        let currentBaseURL = baseURL
        let currentKey = apiKeyText
        discoveryManager.startDiscovery(
            baseURL: currentBaseURL,
            apiKey: currentKey,
            silent: silent
        ) { suggestedModel, suggestedVoice in
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let suggestedModel
            {
                model = suggestedModel
            }
            if voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let suggestedVoice
            {
                voice = suggestedVoice
            }
        }
    }

    private func applyPreset(_ preset: OpenAITTSPreset) {
        if let presetURL = preset.baseURL {
            if baseURL.trimmingCharacters(in: .whitespacesAndNewlines) != presetURL {
                discoveryManager.clear()
            }
            baseURL = presetURL
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model = "tts-1"
            }
            if let suggested = preset.suggestedVoice {
                let currentVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
                if currentVoice.isEmpty || currentVoice == "alloy" || currentVoice == "yunxi" || currentVoice == "zh_default" {
                    voice = suggested
                }
            }
            triggerSilentAutoDiscoveryIfEligible()
        } else if OpenAITTSPreset.matching(baseURL: baseURL) != .custom {
            discoveryManager.clear()
            baseURL = ""
        }
    }
}

// MARK: - Searchable Voice Picker Popover

private struct OpenAITTSVoicePickerPopover: View {
    @Binding var selectedVoice: String
    let gatewayVoices: [OpenAITTSVoiceOption]
    let presetVoices: [OpenAITTSVoiceOption]
    let onSelect: () -> Void

    @State private var query = ""

    private var filteredGatewayVoices: [OpenAITTSVoiceOption] {
        filter(gatewayVoices)
    }

    private var filteredPresetVoices: [OpenAITTSVoiceOption] {
        let gatewayIDs = Set(gatewayVoices.map(\.id))
        let deduped = presetVoices.filter { !gatewayIDs.contains($0.id) }
        return filter(deduped)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                TextField("搜索音色 ID、名称或语种…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(LightThemeTokens.cardBorder, lineWidth: 1)
            )

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !filteredGatewayVoices.isEmpty {
                        sectionHeader("网关返回音色（\(filteredGatewayVoices.count)）")
                        ForEach(filteredGatewayVoices) { option in
                            voiceRow(option)
                        }
                    }

                    if !filteredPresetVoices.isEmpty {
                        sectionHeader(gatewayVoices.isEmpty ? "推荐预设音色（\(filteredPresetVoices.count)）" : "其他常用预设（\(filteredPresetVoices.count)）")
                        ForEach(filteredPresetVoices) { option in
                            voiceRow(option)
                        }
                    }

                    if filteredGatewayVoices.isEmpty && filteredPresetVoices.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("未匹配到预设音色")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(LightThemeTokens.textSecondary)
                            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedQuery.isEmpty {
                                Button {
                                    selectedVoice = trimmedQuery
                                    onSelect()
                                } label: {
                                    Label("直接使用自定义音色「\(trimmedQuery)」", systemImage: "plus.circle")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(LightThemeTokens.activePillText)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 4)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(width: 310)
        .background(LightThemeTokens.cardBackground)
        .preferredColorScheme(.light)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(LightThemeTokens.textTertiary)
            .padding(.top, 4)
            .padding(.bottom, 2)
            .padding(.horizontal, 4)
    }

    private func voiceRow(_ option: OpenAITTSVoiceOption) -> some View {
        let isSelected = selectedVoice.trimmingCharacters(in: .whitespacesAndNewlines) == option.id
        return Button {
            selectedVoice = option.id
            onSelect()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.displayName)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textPrimary)
                        .lineLimit(1)
                    if let detail = option.detail {
                        Text("\(option.id) · \(detail)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .lineLimit(1)
                    } else if option.displayName != option.id {
                        Text(option.id)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? LightThemeTokens.activePillBackground : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func filter(_ options: [OpenAITTSVoiceOption]) -> [OpenAITTSVoiceOption] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return options }
        return options.filter { opt in
            opt.id.lowercased().contains(needle)
                || opt.displayName.lowercased().contains(needle)
                || (opt.detail?.lowercased().contains(needle) ?? false)
        }
    }
}
