import Defaults
import SwiftUI

#if canImport(Translation)
@preconcurrency import Translation
#endif

/// Step-by-step onboarding view guiding users through required permissions and translation service setup.
struct OnboardingView: View {
    let permissionManager: PermissionManager
    let registry: TranslationProviderRegistry
    var onComplete: () -> Void

    @Default(.enabledProviders) private var enabledProviders
    @State private var currentPageIndex = 0
    @State private var hasRequestedScreenRecording = false

    private var openaiProvider: OpenAICompatibleProvider? {
        registry.providers.first { $0.id == "openai" } as? OpenAICompatibleProvider
    }

    enum OnboardingPage: Equatable, Sendable {
        case welcome, accessibility, screenRecording
        case providerSelection, openaiSetup, appleTranslation
    }

    /// Pure page-sequence resolver so unit tests can verify fresh installs never stall on `.openaiSetup`.
    static func resolvedPages(
        enabledProviders: Set<String>,
        availableProviderIDs: Set<String>
    ) -> [OnboardingPage] {
        var result: [OnboardingPage] = [.welcome, .accessibility, .screenRecording, .providerSelection]
        if enabledProviders.contains("openai"), availableProviderIDs.contains("openai") {
            result.append(.openaiSetup)
        }
        #if canImport(Translation)
        if #available(macOS 15.0, *),
           availableProviderIDs.contains("apple"),
           enabledProviders.contains("apple")
        {
            result.append(.appleTranslation)
        }
        #endif
        return result
    }

    private var pages: [OnboardingPage] {
        Self.resolvedPages(
            enabledProviders: enabledProviders,
            availableProviderIDs: Set(registry.providers.map(\.id))
        )
    }

    private var currentPage: OnboardingPage {
        guard currentPageIndex < pages.count else { return pages.last ?? .welcome }
        return pages[currentPageIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Step content
            Group {
                switch currentPage {
                case .welcome:
                    welcomeStep
                case .accessibility:
                    accessibilityStep
                case .screenRecording:
                    screenRecordingStep
                case .providerSelection:
                    providerSelectionStep
                case .openaiSetup:
                    openaiSetupStep
                case .appleTranslation:
                    appleTranslationStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.push(from: currentPageIndex > 0 ? .trailing : .leading))

            Divider()

            // Navigation buttons
            HStack {
                if currentPageIndex > 0 {
                    Button("Previous") {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            currentPageIndex -= 1
                        }
                    }
                }

                Spacer()

                navigationButtons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 380, height: 480)
    }

    // MARK: - Navigation Buttons

    @ViewBuilder
    private var navigationButtons: some View {
        let isLast = currentPageIndex >= pages.count - 1

        switch currentPage {
        case .welcome:
            Button {
                withAnimation(.easeInOut(duration: 0.3)) {
                    currentPageIndex = 1
                }
            } label: {
                Text("Begin Setup")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

        case .accessibility:
            nextStepButton(
                title: "Next",
                isHighlighted: permissionManager.isAccessibilityGranted,
                action: goNext
            )

        case .screenRecording:
            nextStepButton(
                title: "Next",
                isHighlighted: permissionManager.isScreenRecordingGranted,
                action: goNext
            )

        case .providerSelection:
            nextStepButton(
                title: "Next",
                isHighlighted: !enabledProviders.isEmpty,
                action: goNext
            )

        case .openaiSetup:
            HStack(spacing: 12) {
                Button("Skip") { goNext() }
                    .controlSize(.large)
                nextStepButton(
                    title: isLast ? "Get Started" : "Next",
                    isHighlighted: openaiProvider?.isConfigured ?? false,
                    action: goNext
                )
            }

        case .appleTranslation:
            HStack(spacing: 12) {
                Button("Skip") { goNext() }
                    .controlSize(.large)
                nextStepButton(
                    title: "Get Started",
                    isHighlighted: true,
                    action: goNext
                )
            }
        }
    }

    private func goNext() {
        let nextIndex = currentPageIndex + 1
        if nextIndex < pages.count {
            withAnimation(.easeInOut(duration: 0.3)) {
                currentPageIndex = nextIndex
            }
        } else {
            Defaults[.hasCompletedOnboarding] = true
            onComplete()
        }
    }

    // MARK: - Steps

    private var welcomeStep: some View {
        VStack(spacing: 12) {
            Spacer()

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)

            Text("MoePeekPlus")
                .font(.title.bold())

            Text("Menu Bar Translation Tool")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("The following permissions are required.\nWe'll guide you through the setup.")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)

            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var accessibilityStep: some View {
        permissionStep(
            icon: "hand.raised",
            title: "Accessibility Permission",
            description: "MoePeekPlus needs accessibility permission to read your selected text. This is essential for text selection translation.",
            isGranted: permissionManager.isAccessibilityGranted,
            onOpenSettings: { permissionManager.openAccessibilitySettings() }
        )
    }

    private var screenRecordingStep: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "rectangle.dashed.badge.record")
                .font(.system(size: 40))
                .foregroundStyle(permissionManager.isScreenRecordingGranted ? .green : .secondary)

            Text("Screen Recording Permission")
                .font(.title2.bold())

            Text("MoePeekPlus needs screen recording permission for OCR screenshot translation to recognize text on screen.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if permissionManager.isScreenRecordingGranted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
            } else {
                VStack(spacing: 12) {
                    if !hasRequestedScreenRecording {
                        Button("Request Permission") {
                            hasRequestedScreenRecording = true
                            permissionManager.requestScreenRecording()
                        }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                    } else {
                        VStack(spacing: 8) {
                            Button("Open System Settings") {
                                permissionManager.openScreenRecordingSettings()
                            }
                            .controlSize(.large)

                            Text("MoePeekPlus is now listed in Screen Recording settings")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    DraggableAppTokenView()
                        .padding(.horizontal, 24)
                }
            }

            Text("Status updates automatically after granting")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .animation(.easeInOut(duration: 0.3), value: permissionManager.isScreenRecordingGranted)
        .animation(.easeInOut(duration: 0.3), value: hasRequestedScreenRecording)
    }

    // MARK: - Provider Selection Step

    /// Core providers shown during onboarding: built-in Bilibili free translate + free fallback engines.
    static let onboardingProviderIDs = [
        "bilibili-index-translate",
        "google",
        "bing",
        "youdao",
        "apple",
    ]

    private var onboardingProviders: [any TranslationProvider] {
        Self.onboardingProviderIDs.compactMap { id in
            registry.providers.first { $0.id == id }
        }
    }

    private var providerSelectionStep: some View {
        VStack(spacing: 12) {
            Image(systemName: "globe")
                .font(.system(size: 34))
                .foregroundStyle(LightThemeTokens.activePillText)
                .padding(.top, 16)

            Text("选择翻译服务")
                .font(.title3.bold())
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text("已默认开启「B站翻译」，可随时勾选 Google / Bing / Youdao / Apple 作为兜底引擎。")
                .font(.caption)
                .foregroundStyle(LightThemeTokens.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(onboardingProviders, id: \.id) { provider in
                        providerToggleRow(provider)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 2)
            }

            if enabledProviders.isEmpty {
                Label("请至少启用一个翻译服务", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(LightThemeTokens.errorText)
            }

            Text("更多模型与自定义 LLM 可稍后在「偏好设置 → 服务」中配置")
                .font(.caption2)
                .foregroundStyle(LightThemeTokens.textTertiary)
                .padding(.bottom, 10)
        }
    }

    private func providerToggleRow(_ provider: any TranslationProvider) -> some View {
        let isEnabled = enabledProviders.contains(provider.id)
        return Button {
            var current = enabledProviders
            if current.contains(provider.id) {
                current.remove(provider.id)
            } else {
                current.insert(provider.id)
            }
            enabledProviders = current
        } label: {
            HStack(spacing: 10) {
                ProviderIconView(provider: provider, font: .title3, size: 24)
                    .foregroundStyle(isEnabled ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(provider.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                            .lineLimit(1)

                        if provider.id == "bilibili-index-translate" {
                            Text("免费 · 默认")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.localBadgeText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(LightThemeTokens.localBadgeBackground, in: Capsule())
                        }
                    }
                    Text(providerDescription(for: provider.id))
                        .font(.caption2)
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isEnabled ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isEnabled ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isEnabled ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func providerDescription(for id: String) -> String {
        switch id {
        case "bilibili-index-translate": String(localized: "内置公开免费端点，开箱即用，可随时关闭")
        case "google": String(localized: "免费兜底，无需 API Key")
        case "bing": String(localized: "免费兜底，无需 API Key")
        case "youdao": String(localized: "免费兜底，无需 API Key")
        case "apple": String(localized: "系统本地离线翻译，无需 API Key（macOS 15+）")
        case "openai": String(localized: "OpenAI-compatible API, requires API Key")
        case "openrouter": String(localized: "Unified API for 200+ models, requires API Key")
        default: ""
        }
    }

    // MARK: - OpenAI Setup Step

    private var openaiSetupStep: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "key")
                .font(.system(size: 40))
                .foregroundStyle(.orange)

            Text("Configure OpenAI API")
                .font(.title2.bold())

            Text("Enter your API configuration to use the OpenAI translation service.\nYou can also configure this later in Settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if let provider = openaiProvider {
                OpenAIConfigFields(provider: provider, compact: true)
                    .padding(.horizontal, 32)
            }

            Spacer()
        }
    }

    // MARK: - Apple Translation Step

    @ViewBuilder
    private var appleTranslationStep: some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            appleTranslationContent
        } else {
            EmptyView()
        }
        #else
        EmptyView()
        #endif
    }

    #if canImport(Translation)
    @available(macOS 15.0, *)
    private var appleTranslationContent: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "apple.logo")
                .font(.system(size: 40))
                .foregroundStyle(.blue)

            Text("Apple Translation Language Packs")
                .font(.title2.bold())

            Text("Apple Translation requires language packs for offline translation.\nSelect a language pair and download, or do it later in Settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            OnboardingLanguageDownloadView()
                .padding(.horizontal, 24)

            Spacer()
        }
    }
    #endif

    // MARK: - Helpers

    @ViewBuilder
    private func nextStepButton(
        title: LocalizedStringKey,
        isHighlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        if isHighlighted {
            Button(action: action) { Text(title) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        } else {
            Button(action: action) { Text(title) }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
    }

    // MARK: - Shared Permission Step Layout

    private func permissionStep(
        icon: String,
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        isGranted: Bool,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(isGranted ? .green : .secondary)

            Text(title)
                .font(.title2.bold())

            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if isGranted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
            } else {
                VStack(spacing: 12) {
                    Button("Open System Settings") {
                        onOpenSettings()
                    }
                    .controlSize(.large)

                    DraggableAppTokenView()
                        .padding(.horizontal, 24)
                }
            }

            Text("Status updates automatically after granting")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .animation(.easeInOut(duration: 0.3), value: isGranted)
    }
}

// MARK: - Onboarding Language Download View

#if canImport(Translation)
@available(macOS 15.0, *)
private struct OnboardingLanguageDownloadView: View {
    private enum PairStatus {
        case checking, installed, needsDownload, unsupported, unknown

        var label: String {
            switch self {
            case .checking: String(localized: "Checking…")
            case .installed: String(localized: "Installed")
            case .needsDownload: String(localized: "Needs download")
            case .unsupported: String(localized: "Unsupported")
            case .unknown: String(localized: "Unknown")
            }
        }

        var color: Color {
            self == .installed ? .green : .secondary
        }
    }

    @State private var selectedSource = "en"
    @State private var selectedTarget = "zh-Hans"
    @State private var pairStatus: PairStatus?
    @State private var downloadConfiguration: TranslationSession.Configuration?

    private var selectionId: String { "\(selectedSource)-\(selectedTarget)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Source Language", selection: $selectedSource) {
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }
                .labelsHidden()

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)

                Picker("Target Language", selection: $selectedTarget) {
                    ForEach(SupportedLanguages.all, id: \.code) { code, name in
                        Text(name).tag(code)
                    }
                }
                .labelsHidden()
            }

            HStack(spacing: 8) {
                Button("Check & Download") {
                    downloadConfiguration = .init(
                        source: Locale.Language(identifier: selectedSource),
                        target: Locale.Language(identifier: selectedTarget)
                    )
                }
                .controlSize(.small)

                if let pairStatus {
                    Label(pairStatus.label, systemImage: pairStatus == .installed ? "checkmark.circle.fill" : "info.circle")
                        .font(.callout)
                        .foregroundStyle(pairStatus.color)
                }
            }
        }
        .task(id: selectionId) {
            pairStatus = .checking
            let availability = LanguageAvailability()
            let source = Locale.Language(identifier: selectedSource)
            let target = Locale.Language(identifier: selectedTarget)
            let status = await availability.status(from: source, to: target)
            pairStatus = switch status {
            case .installed: .installed
            case .supported: .needsDownload
            case .unsupported: .unsupported
            @unknown default: .unknown
            }
        }
        .translationTask(downloadConfiguration) { session in
            do {
                try await session.prepareTranslation()
                pairStatus = .installed
            } catch {
                let availability = LanguageAvailability()
                let source = Locale.Language(identifier: selectedSource)
                let target = Locale.Language(identifier: selectedTarget)
                let status = await availability.status(from: source, to: target)
                pairStatus = status == .installed ? .installed : .needsDownload
            }
        }
    }
}
#endif
