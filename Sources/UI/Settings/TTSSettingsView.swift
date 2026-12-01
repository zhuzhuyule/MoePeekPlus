import Defaults
import SwiftUI

/// Settings view for TTS configuration: service selection, preferences, and testing.
struct TTSSettingsView: View {
    let registry: TTSProviderRegistry
    let translationRegistry: TranslationProviderRegistry
    let coordinator: TTSCoordinator

    @Default(.ttsProvider) private var selectedProviderID
    @Default(.ttsAccent) private var accent
    @Default(.ttsSpeechRate) private var speechRate
    @Default(.ttsAutoPlaySource) private var autoPlaySource
    @Default(.ttsAutoPlayTarget) private var autoPlayTarget
    @Default(.ttsAutoPlayTargetProvider) private var autoPlayTargetProvider
    @Default(.ttsLanguageRates) private var languageRates

    @State private var isLanguageRatesExpanded = false
    @State private var testText = "Hello, 你好世界"
    @State private var testLanguage = "en"

    var body: some View {
        SettingsLightCanvas {
            // MARK: - Service Selection

            SettingsLightSection(String(localized: "Service")) {
                HStack(spacing: 12) {
                    Text("TTS Service")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("TTS Service", selection: $selectedProviderID) {
                        ForEach(registry.providers, id: \.id) { provider in
                            HStack(spacing: 6) {
                                Image(systemName: provider.iconSystemName)
                                    .frame(width: 16)
                                Text(provider.displayName)
                            }
                            .tag(provider.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }

                SettingsLightDivider()

                (registry.provider(withID: selectedProviderID) ?? registry.activeProvider).makeSettingsView()
            }

            // MARK: - Preferences

            SettingsLightSection(String(localized: "Preferences")) {
                HStack(spacing: 12) {
                    Text("English Accent")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("English Accent", selection: $accent) {
                        ForEach(TTSAccent.allCases, id: \.self) { accent in
                            Text(accent.displayName).tag(accent)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                SettingsLightDivider()

                HStack(spacing: 10) {
                    Text("Default Speech Rate")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Slider(value: $speechRate, in: 0.1 ... 2.0, step: 0.05) {
                        Text("Default Speech Rate")
                    }
                    .labelsHidden()
                    HStack(spacing: 1) {
                        TextField("", value: $speechRate, format: .number.precision(.fractionLength(0...2)))
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .frame(width: 52)
                            .multilineTextAlignment(.trailing)
                        Text("x")
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                }

                SettingsLightDivider()

                Toggle("Auto-play source text", isOn: $autoPlaySource)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: autoPlaySource) { _, on in
                        if on { autoPlayTarget = false }
                    }

                Toggle("Auto-play translation result", isOn: $autoPlayTarget)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: autoPlayTarget) { _, on in
                        if on { autoPlaySource = false }
                    }

                if autoPlayTarget {
                    HStack(spacing: 12) {
                        Text("Auto-play provider")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Picker("Auto-play provider", selection: $autoPlayTargetProvider) {
                            Text("First completed").tag("first")
                            ForEach(translationRegistry.providers, id: \.id) { provider in
                                Text(provider.displayName).tag(provider.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                    }
                }

                SettingsLightDivider()

                DisclosureGroup(isExpanded: $isLanguageRatesExpanded) {
                    VStack(spacing: 8) {
                        ForEach(SupportedLanguages.all, id: \.code) { lang in
                            let hasOverride = languageRates[lang.code] != nil
                            HStack(spacing: 8) {
                                Text(lang.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(LightThemeTokens.textPrimary)
                                    .frame(width: 84, alignment: .leading)
                                Slider(
                                    value: languageRateBinding(for: lang.code),
                                    in: 0.1 ... 2.0,
                                    step: 0.05
                                )
                                HStack(spacing: 1) {
                                    TextField("", value: languageRateBinding(for: lang.code), format: .number.precision(.fractionLength(0...2)))
                                        .textFieldStyle(.roundedBorder)
                                        .monospacedDigit()
                                        .frame(width: 52)
                                        .multilineTextAlignment(.trailing)
                                    Text("x")
                                        .foregroundStyle(LightThemeTokens.textSecondary)
                                }
                                if hasOverride {
                                    Button {
                                        languageRates.removeValue(forKey: lang.code)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(LightThemeTokens.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Reset to default rate")
                                }
                            }
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Per-Language Rate")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { isLanguageRatesExpanded.toggle() }
                }
            }

            // MARK: - Test

            SettingsLightSection(String(localized: "Test")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Test text")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    TextField("Test text", text: $testText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1 ... 3)
                }

                HStack(spacing: 12) {
                    Text("Language")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Spacer()
                    Picker("Language", selection: $testLanguage) {
                        ForEach(SupportedLanguages.all, id: \.code) { lang in
                            Text(lang.name).tag(lang.code)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }

                HStack(spacing: 12) {
                    if coordinator.isPlaying {
                        Button {
                            coordinator.stop()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .controlSize(.regular)

                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            coordinator.speak(testText, language: testLanguage)
                        } label: {
                            Label("Play Test", systemImage: "play.fill")
                        }
                        .controlSize(.regular)
                        .disabled(testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if case let .error(message) = coordinator.playbackState {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(LightThemeTokens.errorText)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private func languageRateBinding(for code: String) -> Binding<Double> {
        Binding(
            get: { languageRates[code] ?? speechRate },
            set: { languageRates[code] = $0 }
        )
    }
}
