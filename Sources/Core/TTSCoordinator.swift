import Defaults
import Foundation
import Observation

@MainActor @Observable
final class TTSCoordinator {
    enum PlaybackState: Equatable {
        case idle
        case loading
        case playing(providerID: String)
        case error(String)
    }

    private(set) var playbackState: PlaybackState = .idle
    /// The text currently being spoken, used to scope UI state per-button.
    private(set) var currentText: String?
    /// Sanitized notice shown when a custom TTS provider fails and falls back to Apple TTS.
    private(set) var lastFallbackNotice: String?
    private var speakTask: Task<Void, Never>?
    private var activePlaybackProvider: (any TTSProvider)?
    private var speakGeneration: UInt64 = 0

    private let registry: TTSProviderRegistry

    init(registry: TTSProviderRegistry) {
        self.registry = registry
    }

    func speak(_ text: String, language: String) {
        stop()
        speakGeneration &+= 1
        let generation = speakGeneration
        currentText = text
        lastFallbackNotice = nil

        speakTask = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.speakGeneration == generation else { return }
            let provider = registry.activeProvider
            activePlaybackProvider = provider
            playbackState = .loading

            do {
                try await performSpeak(provider, text: text, language: language, generation: generation)
            } catch {
                guard !Task.isCancelled,
                      !(error is CancellationError),
                      self.speakGeneration == generation
                else { return }

                let sanitizedError = SensitiveContentGuard.redactSensitiveSecrets(in: error.localizedDescription)

                // Fallback to Apple TTS if the current provider isn't Apple
                if provider.id != AppleTTSProvider.providerID,
                   let apple = registry.provider(withID: AppleTTSProvider.providerID)
                {
                    print("[TTS] \(provider.displayName) failed: \(sanitizedError), falling back to Apple TTS")
                    lastFallbackNotice = String(localized: "\(provider.displayName) 请求失败（\(sanitizedError)），已自动回退至 Apple 系统朗读")
                    activePlaybackProvider = apple
                    do {
                        try await performSpeak(apple, text: text, language: language, generation: generation)
                    } catch {
                        if !Task.isCancelled,
                           !(error is CancellationError),
                           self.speakGeneration == generation
                        {
                            let fallbackErr = SensitiveContentGuard.redactSensitiveSecrets(in: error.localizedDescription)
                            playbackState = .error(fallbackErr)
                        }
                    }
                } else {
                    playbackState = .error(sanitizedError)
                }
            }

            if self.speakGeneration == generation {
                self.speakTask = nil
                self.activePlaybackProvider = nil
            }
        }
    }

    func stop() {
        speakGeneration &+= 1
        speakTask?.cancel()
        speakTask = nil
        activePlaybackProvider?.stop()
        activePlaybackProvider = nil
        currentText = nil
        lastFallbackNotice = nil
        playbackState = .idle
    }

    var isPlaying: Bool {
        if case .playing = playbackState { return true }
        if case .loading = playbackState { return true }
        return false
    }

    func isPlaying(_ text: String) -> Bool {
        isPlaying && currentText == text
    }

    private func performSpeak(
        _ provider: any TTSProvider,
        text: String,
        language: String,
        generation: UInt64
    ) async throws {
        guard !Task.isCancelled, self.speakGeneration == generation else { throw CancellationError() }
        playbackState = .playing(providerID: provider.id)
        let rate = effectiveRate(for: language)
        try await provider.speak(text, language: language, accent: Defaults[.ttsAccent], rate: rate)
        if !Task.isCancelled, self.speakGeneration == generation {
            playbackState = .idle
        }
    }

    private func effectiveRate(for language: String) -> Float {
        if let override = Defaults[.ttsLanguageRates][language] {
            return Float(override)
        }
        return Float(Defaults[.ttsSpeechRate])
    }
}
