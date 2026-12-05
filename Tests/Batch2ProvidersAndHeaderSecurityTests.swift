import Defaults
import Foundation
import Testing
@testable import MoePeekPlus

@Suite("Batch 2 Providers, Onboarding Fallback & Custom LLM Header Security", .serialized)
@MainActor
struct Batch2ProvidersAndHeaderSecurityTests {

    // MARK: - AC-1.1: Built-in Bilibili Free Translate Registration & Defaults

    @Test func bilibiliIndexTranslateIsBuiltInFreeAndEnabledByDefault() throws {
        // Fresh-install default enabledProviders is strictly ["bilibili-index-translate"]
        #expect(Defaults.Keys.enabledProviders.defaultValue == ["bilibili-index-translate"])

        let registry = TranslationProviderRegistry.builtIn()
        let provider = try #require(registry.provider(withID: "bilibili-index-translate") as? OpenAICompatibleProvider)

        // Save and restore any local state for deterministic testing
        let savedKey = KeychainSecretStore.shared.secret(forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
        let savedCleared = Defaults[provider.userClearedAPIKeyKey]
        let savedBaseURL = Defaults[provider.baseURLKey]
        let savedModel = Defaults[provider.modelKey]
        let savedVisionObject = UserDefaults.standard.object(forKey: provider.supportsVisionKey.name)
        let savedMigratedObject = UserDefaults.standard.object(forKey: Defaults.Keys.hasMigratedBilibiliDefaultVision.name)
        defer {
            if savedKey.isEmpty {
                KeychainSecretStore.shared.deleteSecret(forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
            } else {
                KeychainSecretStore.shared.setSecret(savedKey, forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
            }
            Defaults[provider.userClearedAPIKeyKey] = savedCleared
            Defaults[provider.baseURLKey] = savedBaseURL
            Defaults[provider.modelKey] = savedModel
            if let savedVisionObject {
                UserDefaults.standard.set(savedVisionObject, forKey: provider.supportsVisionKey.name)
            } else {
                UserDefaults.standard.removeObject(forKey: provider.supportsVisionKey.name)
            }
            if let savedMigratedObject {
                UserDefaults.standard.set(savedMigratedObject, forKey: Defaults.Keys.hasMigratedBilibiliDefaultVision.name)
            } else {
                UserDefaults.standard.removeObject(forKey: Defaults.Keys.hasMigratedBilibiliDefaultVision.name)
            }
        }

        // Simulate fresh-install (no persisted supportsVision value)
        UserDefaults.standard.removeObject(forKey: provider.supportsVisionKey.name)
        provider.restoreDefaultAPIKey()
        Defaults[provider.baseURLKey] = provider.baseURLKey.defaultValue
        Defaults[provider.modelKey] = provider.modelKey.defaultValue

        #expect(provider.displayName == "B站翻译")
        #expect(provider.category == .freeTranslation)
        #expect(provider.baseURLKey.defaultValue == "https://index-translate.bilibili.com/v1")
        #expect(provider.modelKey.defaultValue == "Index-Translate-35B-A3B")
        #expect(provider.defaultAPIKey == "abc")
        #expect(provider.isPublicFreeEndpoint == true)
        #expect(provider.acceptsMarkdownInput == true)
        #expect(provider.supportsVisionImageInput == true)
        #expect(provider.supportsVisionKey.defaultValue == true)
        #expect(Defaults[provider.supportsVisionKey] == true)
        #expect(provider.rawAPIKey == "abc")
        #expect(provider.isConfigured == true)

        let request = try provider.buildRequest(text: "Hello", sourceLang: "en", targetLang: "zh-Hans", model: "Index-Translate-35B-A3B")
        #expect(request.url?.absoluteString == "https://index-translate.bilibili.com/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
    }

    // MARK: - AC-1.1b: One-Time Idempotent Upgrade Migration & Vision Routing for Bilibili VLM

    @Test func bilibiliDefaultVisionOneTimeMigrationUpgradesLegacyFalseAndRespectsManualDisable() throws {
        let visionKeyName = VisionCapabilityChecker.supportsVisionKey(for: "bilibili-index-translate").name
        let migratedKeyName = Defaults.Keys.hasMigratedBilibiliDefaultVision.name
        let savedVisionObject = UserDefaults.standard.object(forKey: visionKeyName)
        let savedMigratedObject = UserDefaults.standard.object(forKey: migratedKeyName)
        defer {
            if let savedVisionObject {
                UserDefaults.standard.set(savedVisionObject, forKey: visionKeyName)
            } else {
                UserDefaults.standard.removeObject(forKey: visionKeyName)
            }
            if let savedMigratedObject {
                UserDefaults.standard.set(savedMigratedObject, forKey: migratedKeyName)
            } else {
                UserDefaults.standard.removeObject(forKey: migratedKeyName)
            }
        }

        // 1. Simulate legacy installation where migration flag is unset and supportsVision was explicitly false
        UserDefaults.standard.removeObject(forKey: migratedKeyName)
        UserDefaults.standard.set(false, forKey: visionKeyName)

        let upgradedRegistry = TranslationProviderRegistry.builtIn()
        let provider = try #require(upgradedRegistry.provider(withID: "bilibili-index-translate") as? OpenAICompatibleProvider)
        #expect(Defaults[.hasMigratedBilibiliDefaultVision] == true)
        #expect(Defaults[provider.supportsVisionKey] == true)

        // 2. User manually disables VLM after upgrade -> subsequent initializations must NOT overwrite back to true
        Defaults[provider.supportsVisionKey] = false
        #expect(Defaults[provider.supportsVisionKey] == false)

        let relaunchedRegistry = TranslationProviderRegistry.builtIn()
        let relaunchedProvider = try #require(relaunchedRegistry.provider(withID: "bilibili-index-translate") as? OpenAICompatibleProvider)
        TranslationProviderRegistry.migrateBilibiliDefaultVisionIfNeeded()
        #expect(Defaults[.hasMigratedBilibiliDefaultVision] == true)
        #expect(Defaults[relaunchedProvider.supportsVisionKey] == false)
    }

    @Test func bilibiliFreeTranslationRoutesThroughVisionCapabilityCheckerAndModelTierRouter() throws {
        let builtIn = TranslationProviderRegistry.builtIn()
        let bilibili = try #require(builtIn.provider(withID: "bilibili-index-translate") as? OpenAICompatibleProvider)

        let savedKey = KeychainSecretStore.shared.secret(forKey: bilibili.apiKeyKey.name, legacyDefaultsKey: bilibili.apiKeyKey.name)
        let savedCleared = Defaults[bilibili.userClearedAPIKeyKey]
        let savedBaseURL = Defaults[bilibili.baseURLKey]
        let savedModel = Defaults[bilibili.modelKey]
        let savedVisionObject = UserDefaults.standard.object(forKey: bilibili.supportsVisionKey.name)
        defer {
            if savedKey.isEmpty {
                KeychainSecretStore.shared.deleteSecret(forKey: bilibili.apiKeyKey.name, legacyDefaultsKey: bilibili.apiKeyKey.name)
            } else {
                KeychainSecretStore.shared.setSecret(savedKey, forKey: bilibili.apiKeyKey.name, legacyDefaultsKey: bilibili.apiKeyKey.name)
            }
            Defaults[bilibili.userClearedAPIKeyKey] = savedCleared
            Defaults[bilibili.baseURLKey] = savedBaseURL
            Defaults[bilibili.modelKey] = savedModel
            if let savedVisionObject {
                UserDefaults.standard.set(savedVisionObject, forKey: bilibili.supportsVisionKey.name)
            } else {
                UserDefaults.standard.removeObject(forKey: bilibili.supportsVisionKey.name)
            }
        }

        bilibili.restoreDefaultAPIKey()
        Defaults[bilibili.baseURLKey] = bilibili.baseURLKey.defaultValue
        Defaults[bilibili.modelKey] = bilibili.modelKey.defaultValue
        Defaults[bilibili.supportsVisionKey] = true

        let isolatedRegistry = TranslationProviderRegistry(
            providers: [bilibili, GoogleTranslateProvider()],
            enabledProviderIDs: { ["bilibili-index-translate"] },
            providerOrder: { ["bilibili-index-translate"] },
            onDemandProviderIDs: { [] }
        )

        // 1. VisionCapabilityChecker recognizes bilibili-index-translate (.freeTranslation) as vision-capable
        #expect(VisionCapabilityChecker.supportsVision(provider: bilibili, modelID: "Index-Translate-35B-A3B") == true)
        let configuredVision = VisionCapabilityChecker.configuredVisionProviders(in: isolatedRegistry)
        #expect(configuredVision.map(\.id).contains("bilibili-index-translate"))

        // 2. ModelTierRouter.resolveVision auto-matches bilibili-index-translate when no explicit vision target is set
        let autoResolution = ModelTierRouter.resolveVision(
            config: ModelTierConfig(),
            in: isolatedRegistry
        )
        #expect(autoResolution.didFallback == false)
        #expect(autoResolution.provider?.id == "bilibili-index-translate")

        // 3. ModelTierRouter.resolveVision honors explicit vision target pointing at bilibili-index-translate
        let explicitResolution = ModelTierRouter.resolveVision(
            config: ModelTierConfig(vision: ModelRouteTarget(providerID: "bilibili-index-translate")),
            in: isolatedRegistry
        )
        #expect(explicitResolution.didFallback == false)
        #expect(explicitResolution.provider?.id == "bilibili-index-translate")

        // 4. When user manually disables supportsVision, auto-discovery excludes bilibili-index-translate
        Defaults[bilibili.supportsVisionKey] = false
        #expect(VisionCapabilityChecker.supportsVision(provider: bilibili, modelID: "Index-Translate-35B-A3B") == false)
        let afterDisable = VisionCapabilityChecker.configuredVisionProviders(in: isolatedRegistry)
        #expect(!afterDisable.map(\.id).contains("bilibili-index-translate"))
    }

    // MARK: - AC-1.2: Public Endpoint Security Redline, User Key Override & One-Click Disable

    @Test func bilibiliPublicEndpointNeverTriggersPrivateNetworkAndRespectsUserClearAndDisable() throws {
        let endpoint = "https://index-translate.bilibili.com/v1"
        // Security redline: public HTTPS domain must NEVER be misclassified as private/self-hosted
        #expect(ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(endpoint) == false)
        #expect(ProviderEndpointURL.isLocalOrPrivateNetwork(endpoint) == false)

        let registry = TranslationProviderRegistry.builtIn()
        let provider = try #require(registry.provider(withID: "bilibili-index-translate") as? OpenAICompatibleProvider)

        let savedKey = KeychainSecretStore.shared.secret(forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
        let savedCleared = Defaults[provider.userClearedAPIKeyKey]
        let savedEnabled = Defaults[.enabledProviders]
        let savedOrder = Defaults[.providerOrder]
        defer {
            if savedKey.isEmpty {
                KeychainSecretStore.shared.deleteSecret(forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
            } else {
                KeychainSecretStore.shared.setSecret(savedKey, forKey: provider.apiKeyKey.name, legacyDefaultsKey: provider.apiKeyKey.name)
            }
            Defaults[provider.userClearedAPIKeyKey] = savedCleared
            Defaults[.enabledProviders] = savedEnabled
            Defaults[.providerOrder] = savedOrder
        }

        // 1. Default state -> reads "abc"
        provider.restoreDefaultAPIKey()
        #expect(provider.rawAPIKey == "abc")
        #expect(provider.isConfigured == true)

        // 2. User clears key -> stays empty, never auto-refills "abc"
        provider.setAPIKey("")
        #expect(Defaults[provider.userClearedAPIKeyKey] == true)
        #expect(provider.rawAPIKey.isEmpty)
        #expect(provider.isConfigured == false)

        // 3. User sets custom key -> respected without overwrite
        provider.setAPIKey("sk-user-override-123")
        #expect(Defaults[provider.userClearedAPIKeyKey] == false)
        #expect(provider.rawAPIKey == "sk-user-override-123")
        #expect(provider.isConfigured == true)

        // 4. Restore default -> returns to "abc"
        provider.restoreDefaultAPIKey()
        #expect(provider.rawAPIKey == "abc")
        #expect(provider.isConfigured == true)

        // 5. One-click disable removes from enabledProviders and falls back when empty
        Defaults[.enabledProviders] = ["bilibili-index-translate"]
        Defaults[.providerOrder] = ["bilibili-index-translate"]
        provider.disableAndFallbackIfEmpty(fallbackProviderID: "google")
        #expect(!Defaults[.enabledProviders].contains("bilibili-index-translate"))
        #expect(Defaults[.enabledProviders].contains("google"))
    }

    // MARK: - AC-1.3: Onboarding & ModelTierRouter Fresh-Install & Fallback Behavior

    @Test func onboardingSkipsOpenAISetupByDefaultAndRouterFallsBackToFreeEnginesWhenDisabled() {
        let registry = TranslationProviderRegistry.builtIn()
        let availableIDs = Set(registry.providers.map(\.id))

        // Fresh install default enabledProviders == ["bilibili-index-translate"] -> never stalls on .openaiSetup
        let freshPages = OnboardingView.resolvedPages(
            enabledProviders: Defaults.Keys.enabledProviders.defaultValue,
            availableProviderIDs: availableIDs
        )
        #expect(!freshPages.contains(.openaiSetup))
        #expect(freshPages.contains(.providerSelection))

        // Onboarding displays Bilibili free translate + Google / Bing / Youdao / Apple fallbacks
        #expect(OnboardingView.onboardingProviderIDs == [
            "bilibili-index-translate",
            "google",
            "bing",
            "youdao",
            "apple",
        ])

        // If Bilibili is disabled and Google/Bing/Youdao are enabled, ModelTierRouter falls back cleanly
        let fallbackRegistry = TranslationProviderRegistry(
            providers: [
                GoogleTranslateProvider(),
                BingTranslateProvider(),
                YoudaoTranslateProvider(),
            ],
            enabledProviderIDs: { ["google", "bing", "youdao"] },
            providerOrder: { ["google", "bing", "youdao"] },
            onDemandProviderIDs: { [] }
        )
        let resolution = ModelTierRouter.resolve(
            tier: .translation,
            config: ModelTierConfig(
                translation: ModelRouteTarget(providerID: "bilibili-index-translate"),
                translationInheritsPrimary: false
            ),
            in: fallbackRegistry,
            requireLLM: false
        )
        #expect(resolution.didFallback == true)
        #expect(resolution.provider?.id == "google")
    }

    // MARK: - AC-1.4: Custom LLM Form Validation, Backward Decoding, Header Injection Defense & Keychain Cleanup

    @Test func customProviderBackwardDecodingValidationHeaderDefenseAndKeychainCleanup() throws {
        // 1. Legacy JSON without protocolKind & customHeaders decodes cleanly with defaults
        let legacyJSON = Data("""
        {
            "id": "custom_legacy_01",
            "name": "Legacy Gateway",
            "defaultBaseURL": "https://gateway.example.com/v1",
            "defaultModel": "qwen-max",
            "supportsVision": true
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(CustomProviderDefinition.self, from: legacyJSON)
        #expect(decoded.id == "custom_legacy_01")
        #expect(decoded.protocolKind == .openAIChatCompletions)
        #expect(decoded.customHeaders.isEmpty)
        #expect(decoded.supportsVision == true)

        // 2. Form validation rejects empty fields, bad URL, CRLF injection, and reserved headers
        let missingName = CustomProviderFormValidator.validate(name: " ", baseURL: "https://api.example.com/v1", defaultModel: "m1", headers: [])
        #expect(!missingName.isValid)

        let badURL = CustomProviderFormValidator.validate(name: "GW", baseURL: "ftp://invalid", defaultModel: "m1", headers: [])
        #expect(!badURL.isValid)

        let crlfHeader = CustomProviderFormValidator.validate(
            name: "GW",
            baseURL: "https://api.example.com/v1",
            defaultModel: "m1",
            headers: [CustomHeaderDraftRow(name: "X-Trace", value: "abc\r\nX-Injected: evil")]
        )
        #expect(!crlfHeader.isValid)

        for reserved in ["Host", "host", "Content-Length", "content-type", "Connection", "Transfer-Encoding"] {
            let res = CustomProviderFormValidator.validate(
                name: "GW",
                baseURL: "https://api.example.com/v1",
                defaultModel: "m1",
                headers: [CustomHeaderDraftRow(name: reserved, value: "spoofed")]
            )
            #expect(!res.isValid, "Expected reserved header \(reserved) to be rejected")
        }

        let validForm = CustomProviderFormValidator.validate(
            name: "My Gateway",
            baseURL: "https://gateway.example.com/v1/",
            defaultModel: "deepseek-r1",
            headers: [CustomHeaderDraftRow(name: "X-Custom-Tenant", value: "team-alpha")]
        )
        #expect(validForm.isValid)
        #expect(validForm.normalizedBaseURL == "https://gateway.example.com/v1")
        #expect(validForm.sanitizedHeaders == ["X-Custom-Tenant": "team-alpha"])

        // 3. Direct buildRequest defense: injects valid headers, drops CRLF/control/empty & reserved headers
        let directProvider = OpenAICompatibleProvider(
            id: "custom_header_defense_\(UUID().uuidString.prefix(8))",
            displayName: "Defense Test",
            category: .custom,
            defaultBaseURL: "https://gateway.example.com/v1",
            defaultModel: "test-model",
            isCustom: true,
            extraHeaders: [
                "X-Valid-Header": "ok-123",
                "X-Bad-CRLF": "val\r\nInjected: 1",
                "Bad\nName": "val",
                "X-Control": "val\u{0000}nul",
                "": "empty-name",
                "X-Empty-Val": "   ",
                "Host": "evil.example.com",
                "content-type": "text/plain",
                "Content-Length": "9999",
                "Connection": "close",
                "Transfer-Encoding": "chunked",
            ]
        )
        defer { OpenAICompatibleProvider.cleanupDefaults(for: directProvider.id) }

        let req = try directProvider.buildRequest(text: "hi", sourceLang: "en", targetLang: "zh-Hans", model: "test-model")
        #expect(req.value(forHTTPHeaderField: "X-Valid-Header") == "ok-123")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "Host") == nil)
        #expect(req.value(forHTTPHeaderField: "Content-Length") == nil)
        #expect(req.value(forHTTPHeaderField: "Connection") == nil)
        #expect(req.value(forHTTPHeaderField: "Transfer-Encoding") == nil)
        #expect(req.value(forHTTPHeaderField: "X-Bad-CRLF") == nil)
        #expect(req.value(forHTTPHeaderField: "X-Control") == nil)
        #expect(req.value(forHTTPHeaderField: "X-Empty-Val") == nil)

        // 4. Registry add + delete cleans up Keychain secret
        let savedCustoms = Defaults[.customProviders]
        let savedEnabled = Defaults[.enabledProviders]
        let savedOrder = Defaults[.providerOrder]
        defer {
            Defaults[.customProviders] = savedCustoms
            Defaults[.enabledProviders] = savedEnabled
            Defaults[.providerOrder] = savedOrder
        }

        let registry = TranslationProviderRegistry(providers: [])
        let customDef = CustomProviderDefinition(
            id: "custom_cleanup_\(UUID().uuidString.prefix(8))",
            name: "Temp Custom",
            defaultBaseURL: "https://gateway.example.com/v1",
            defaultModel: "m1",
            supportsVision: false,
            protocolKind: .openAIChatCompletions,
            customHeaders: ["X-App": "MoePeekPlus"]
        )
        registry.addCustomProvider(customDef)
        let added = try #require(registry.provider(withID: customDef.id) as? OpenAICompatibleProvider)
        added.setAPIKey("sk-temp-secret-999")
        #expect(added.rawAPIKey == "sk-temp-secret-999")

        registry.removeCustomProvider(id: customDef.id)
        #expect(registry.provider(withID: customDef.id) == nil)
        #expect(KeychainSecretStore.shared.secret(forKey: added.apiKeyKey.name, legacyDefaultsKey: added.apiKeyKey.name).isEmpty)
    }
}
