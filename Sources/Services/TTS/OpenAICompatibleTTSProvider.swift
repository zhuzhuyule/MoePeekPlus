import AVFoundation
import Defaults
import Foundation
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
        audioPlayer.delegate = self
        guard audioPlayer.prepareToPlay(), audioPlayer.play() else {
            throw TTSError.playbackFailed(String(localized: "Unable to play synthesized audio."))
        }
        player = audioPlayer

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                self.continuation = cont
                lock.unlock()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    @MainActor func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        resumeOnce(with: .success(()))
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

    private func resumeOnce(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

// MARK: - Quick Presets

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
        // Reject any control character (CR/LF/NUL/TAB/DEL/C0/C1) BEFORE trimming whitespace.
        if rawBaseURL.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }

        let trimmed = rawBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty else { return nil }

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

        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }

        let lowerPath = path.lowercased()
        if lowerPath.hasSuffix("/audio/speech") {
            components.path = path
        } else if lowerPath.hasSuffix("/v1") {
            components.path = path + "/audio/speech"
        } else if path.isEmpty {
            components.path = "/v1/audio/speech"
        } else {
            components.path = path + "/v1/audio/speech"
        }

        return components.url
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
            let bounded = data.prefix(2_048)
            var rawBody = String(decoding: bounded, as: UTF8.self)
            if let normalizedKey = ProviderEndpointURL.normalizedAPIKey(apiKey), !normalizedKey.isEmpty {
                rawBody = rawBody.replacingOccurrences(of: normalizedKey, with: "[REDACTED]")
            }
            let sanitized = TranslationError.sanitizedErrorMessage(rawBody, maxLength: 160)
            let detail = sanitized.isEmpty ? "HTTP \(httpResponse.statusCode)" : "HTTP \(httpResponse.statusCode): \(sanitized)"
            throw TTSError.networkError(detail)
        }

        if httpResponse.expectedContentLength > Int64(maxAudioBytes) || data.count > maxAudioBytes {
            throw TTSError.networkError(String(localized: "TTS audio payload exceeded 10 MiB limit."))
        }

        guard !data.isEmpty else {
            throw TTSError.networkError(String(localized: "TTS server returned empty audio data."))
        }

        if let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
           contentType.contains("text/html")
        {
            throw TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))
        }

        if looksLikeHTMLPayload(data) {
            throw TTSError.networkError(String(localized: "TTS server returned HTML instead of audio."))
        }

        return data
    }

    private static func looksLikeHTMLPayload(_ data: Data) -> Bool {
        let prefixBytes = data.prefix(256)
        guard let text = String(data: prefixBytes, encoding: .utf8) else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("<!doctype html")
            || trimmed.hasPrefix("<html")
            || trimmed.hasPrefix("<head")
            || trimmed.hasPrefix("<body")
    }

    // MARK: - Playback Execution

    @MainActor func speak(
        _ text: String,
        language _: String,
        accent _: TTSAccent,
        rate: Float
    ) async throws {
        stop()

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
            let (data, response) = try await runWithHardTimeout(.seconds(hardTimeout)) {
                try await fetchSession.data(for: request)
            }
            return try Self.validateAudioResponse(data: data, response: response, redactingAPIKey: apiKey)
        }
        inFlightTask = fetchTask

        let audioData: Data
        do {
            audioData = try await fetchTask.value
            inFlightTask = nil
        } catch {
            inFlightTask = nil
            throw error
        }

        try Task.checkCancellation()

        let player = audioPlayerFactory()
        activePlayer = player
        defer {
            if activePlayer === player {
                activePlayer = nil
            }
        }
        try await player.play(data: audioData)
    }

    @MainActor func stop() {
        inFlightTask?.cancel()
        inFlightTask = nil
        activePlayer?.stop()
        activePlayer = nil
    }

    @MainActor func makeSettingsView() -> AnyView {
        AnyView(OpenAICompatibleTTSSettingsView(secretStore: secretStore, apiKeyAccount: apiKeyAccount))
    }
}

// MARK: - Minimalist Light-Theme Settings View

struct OpenAICompatibleTTSSettingsView: View {
    let secretStore: KeychainSecretStore
    let apiKeyAccount: String

    @Default(.ttsOpenAIBaseURL) private var baseURL
    @Default(.ttsOpenAIModel) private var model
    @Default(.ttsOpenAIVoice) private var voice

    @State private var apiKeyText: String = ""
    @State private var lastPersistedAPIKey: String = ""
    @State private var didLoadSecret = false

    init(
        secretStore: KeychainSecretStore = .shared,
        apiKeyAccount: String = KeychainSecretStore.openAITTSAPIKeyAccount
    ) {
        self.secretStore = secretStore
        self.apiKeyAccount = apiKeyAccount
    }

    private var selectedPreset: OpenAITTSPreset {
        OpenAITTSPreset.matching(baseURL: baseURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Quick preset row (populates fields without locking)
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
            }

            SettingsLightDivider()

            // Field 1: Base URL
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Base URL")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    if !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if OpenAICompatibleTTSProvider.resolvedSpeechURL(from: baseURL) != nil {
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
            }

            // Field 2 & 3: Model & Voice
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Model")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("tts-1", text: $model)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Voice")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("yunxi / zh_default", text: $voice)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }
            }

            // Field 4: API Key / Token (Keychain only, buffered @State)
            VStack(alignment: .leading, spacing: 4) {
                Text("API Key / Token（安全存储于 Keychain）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                SecureField("Optional Bearer Token", text: $apiKeyText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: apiKeyText) { _, newValue in
                        guard didLoadSecret, newValue != lastPersistedAPIKey else { return }
                        lastPersistedAPIKey = newValue
                        secretStore.setSecret(newValue, forKey: apiKeyAccount)
                    }
            }

            Text("支持公网 HTTPS 与局域网 / Tailscale HTTP，自动规范化为 /audio/speech；若请求超时、鉴权失败或解码异常，将自动回退系统朗读。")
                .font(.system(size: 11))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            loadSecretIfNeeded()
        }
    }

    private func loadSecretIfNeeded() {
        let stored = secretStore.secret(forKey: apiKeyAccount)
        lastPersistedAPIKey = stored
        apiKeyText = stored
        didLoadSecret = true
    }

    private func applyPreset(_ preset: OpenAITTSPreset) {
        if let presetURL = preset.baseURL {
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
        } else if OpenAITTSPreset.matching(baseURL: baseURL) != .custom {
            baseURL = ""
        }
    }
}
