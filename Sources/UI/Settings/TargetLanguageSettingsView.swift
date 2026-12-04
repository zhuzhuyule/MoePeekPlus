import Defaults
import SwiftUI

/// Manages the ordered shortlist used by target-language pickers.
struct TargetLanguageSettingsView: View {
    @Default(.targetLanguage) private var targetLanguage
    @Default(.favoriteTargetLanguages) private var favoriteTargetLanguages

    private var selectedCodes: [String] {
        SupportedLanguages.normalizedTargetCodes(favoriteTargetLanguages)
    }

    private var availableCodes: [String] {
        SupportedLanguages.codes.filter { !selectedCodes.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Translate to:")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                Spacer()
                Picker("Translate to:", selection: targetLanguageSelection) {
                    ForEach(
                        SupportedLanguages.targetPickerCodes(
                            favoriteTargetLanguages,
                            selectedTarget: targetLanguage
                        ),
                        id: \.self
                    ) { code in
                        Text(displayName(for: code)).tag(code)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
            }

            DisclosureGroup("Favorite Target Languages") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(selectedCodes.enumerated()), id: \.element) { index, code in
                        HStack(spacing: 8) {
                            Text(displayName(for: code))
                                .font(.system(size: 12))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                            Spacer()

                            Button {
                                move(code, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == selectedCodes.startIndex)
                            .help("Move Up")

                            Button {
                                move(code, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == selectedCodes.index(before: selectedCodes.endIndex))
                            .help("Move Down")

                            Button {
                                remove(code)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(selectedCodes.count == 1)
                            .help("Remove")
                        }
                    }

                    HStack {
                        Menu("Add Language") {
                            ForEach(availableCodes, id: \.self) { code in
                                Button(displayName(for: code)) {
                                    favoriteTargetLanguages = selectedCodes + [code]
                                }
                            }
                        }
                        .disabled(availableCodes.isEmpty)

                        Spacer()
                    }

                    Text("Choose and order the languages shown in target-language menus. Source detection still uses the full language catalog.")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .padding(.top, 6)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(LightThemeTokens.textPrimary)
            .onAppear(perform: reconcilePersistedValues)
        }
    }

    private func displayName(for code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private var targetLanguageSelection: Binding<String> {
        Binding(
            get: {
                SupportedLanguages.resolvedTarget(
                    targetLanguage,
                    favoriteCodes: favoriteTargetLanguages
                )
            },
            set: { newValue in
                if targetLanguage != newValue {
                    targetLanguage = newValue
                }
            }
        )
    }

    private func move(_ code: String, by offset: Int) {
        var codes = selectedCodes
        guard let sourceIndex = codes.firstIndex(of: code) else { return }
        let destinationIndex = sourceIndex + offset
        guard codes.indices.contains(destinationIndex) else { return }
        codes.swapAt(sourceIndex, destinationIndex)
        favoriteTargetLanguages = codes
    }

    private func remove(_ code: String) {
        let remaining = selectedCodes.filter { $0 != code }
        guard !remaining.isEmpty else { return }
        favoriteTargetLanguages = remaining
        if targetLanguage == code {
            targetLanguage = remaining[0]
        }
    }

    private func reconcilePersistedValues() {
        let normalized = SupportedLanguages.normalizedTargetCodes(favoriteTargetLanguages)
        let resolvedFavorites = normalized.isEmpty
            ? SupportedLanguages.defaultTargetCodes
            : normalized
        if favoriteTargetLanguages != resolvedFavorites {
            favoriteTargetLanguages = resolvedFavorites
        }
        let resolvedTarget = SupportedLanguages.resolvedTarget(
            targetLanguage,
            favoriteCodes: resolvedFavorites
        )
        if targetLanguage != resolvedTarget {
            targetLanguage = resolvedTarget
        }
    }
}
