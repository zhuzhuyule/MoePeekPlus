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

        guard var components = URLComponents(string: trimmed),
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
    @State private var apiKeyPersistTask: Task<Void, Never>?
    @FocusState private var isAPIKeyFocused: Bool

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
                    .focused($isAPIKeyFocused)
                    .onSubmit { flushAPIKeyPersist() }
                    .onChange(of: apiKeyText) { _, _ in
                        scheduleAPIKeyPersist()
                    }
                    .onChange(of: isAPIKeyFocused) { _, focused in
                        if !focused { flushAPIKeyPersist() }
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
        .onDisappear {
            flushAPIKeyPersist()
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
