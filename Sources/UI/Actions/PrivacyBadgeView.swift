import Defaults
import SwiftUI

/// Explicit data-egress privacy badge rendered across OCR, Explain, and Ask cards.
enum PrivacyBadgeKind: Equatable, Sendable {
    case localVision
    case selfHostedGateway(label: String?)
    case localModel
    case localCLIAccount(label: String?)
    case cloudLLM
    case vlmImageOutbound

    var title: String {
        switch self {
        case .localVision:
            return String(localized: "本地 Vision")
        case let .selfHostedGateway(label):
            return label ?? String(localized: "自有网关")
        case .localModel:
            return String(localized: "本地模型")
        case let .localCLIAccount(label):
            return label ?? String(localized: "本地 CLI · 已登录账号")
        case .cloudLLM:
            return String(localized: "外部 LLM")
        case .vlmImageOutbound:
            return String(localized: "VLM 原图外发")
        }
    }

    /// Concise badge label for narrow single-row surfaces (e.g. Pure OCR footer).
    /// Full descriptive title remains available via `.help(kind.title)`.
    var compactTitle: String {
        switch self {
        case .localVision:
            return String(localized: "本地 Vision")
        case .selfHostedGateway:
            return String(localized: "自有网关")
        case .localModel:
            return String(localized: "本地模型")
        case .localCLIAccount:
            return String(localized: "本地 CLI")
        case .cloudLLM:
            return String(localized: "外部LLM")
        case .vlmImageOutbound:
            return String(localized: "VLM外发")
        }
    }

    var iconSystemName: String {
        switch self {
        case .localVision, .localModel:
            return "lock.fill"
        case .localCLIAccount:
            return "terminal.fill"
        case .selfHostedGateway:
            return "house.fill"
        case .cloudLLM:
            return "cloud.fill"
        case .vlmImageOutbound:
            return "eye.fill"
        }
    }

    var foregroundColor: Color {
        switch self {
        case .localVision, .localModel:
            return LightThemeTokens.localBadgeText
        case .localCLIAccount:
            return LightThemeTokens.localCLIBadgeText
        case .selfHostedGateway:
            return LightThemeTokens.indraBadgeText
        case .cloudLLM:
            return LightThemeTokens.textSecondary
        case .vlmImageOutbound:
            return LightThemeTokens.fallbackBannerText
        }
    }

    var backgroundColor: Color {
        switch self {
        case .localVision, .localModel:
            return LightThemeTokens.localBadgeBackground
        case .localCLIAccount:
            return LightThemeTokens.localCLIBadgeBackground
        case .selfHostedGateway:
            return LightThemeTokens.indraBadgeBackground
        case .cloudLLM:
            return LightThemeTokens.subtleSurface
        case .vlmImageOutbound:
            return LightThemeTokens.fallbackBannerBackground
        }
    }

    static func forOCREngine(_ engine: OCREngineKind, endpointURL: String? = nil) -> PrivacyBadgeKind {
        switch engine {
        case .appleVision:
            return .localVision
        case .gatewayIndra:
            return .selfHostedGateway(label: String(localized: "自有网关 · Indra"))
        case .gatewayRapidOCR:
            return .selfHostedGateway(label: String(localized: "自有网关 · RapidOCR"))
        case .gatewayCustom, .remoteGateway:
            return .selfHostedGateway(label: String(localized: "自有网关"))
        case .vlmModel:
            if let endpointURL = endpointURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !endpointURL.isEmpty
            {
                if ProviderEndpointURL.isLoopbackHost(endpointURL) {
                    return .localModel
                }
                if ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(endpointURL) {
                    return .selfHostedGateway(label: String(localized: "自有网关 · VLM"))
                }
            }
            return .vlmImageOutbound
        }
    }

    @MainActor
    static func endpointURL(for provider: (any TranslationProvider)?) -> String? {
        if let slot = provider as? ModelSlotProvider,
           let effectiveURL = slot.effectiveBaseURL
        {
            return effectiveURL
        }
        let base: (any TranslationProvider)? = (provider as? ModelSlotProvider)?.inner ?? provider
        if let ollama = base as? OllamaProvider { return Defaults[ollama.baseURLKey] }
        if let lmStudio = base as? LMStudioProvider { return Defaults[lmStudio.baseURLKey] }
        if let openAI = base as? OpenAICompatibleProvider { return Defaults[openAI.baseURLKey] }
        if let anthropic = base as? AnthropicProvider { return Defaults[anthropic.baseURLKey] }
        if let deeplx = base as? DeepLXProvider { return Defaults[deeplx.baseURLKey] }
        return nil
    }

    static func forEndpointURL(_ baseURL: String, isVLMDirect: Bool = false) -> PrivacyBadgeKind {
        if ProviderEndpointURL.isLoopbackHost(baseURL) {
            return .localModel
        }
        if ProviderEndpointURL.isSelfHostedOrPrivateEndpoint(baseURL) {
            return isVLMDirect ? .vlmImageOutbound : .selfHostedGateway(label: nil)
        }
        return isVLMDirect ? .vlmImageOutbound : .cloudLLM
    }

    @MainActor
    static func forProvider(_ provider: (any TranslationProvider)?, isVLMDirect: Bool = false) -> PrivacyBadgeKind {
        if let slot = provider as? ModelSlotProvider,
           let effectiveURL = slot.effectiveBaseURL
        {
            return forEndpointURL(effectiveURL, isVLMDirect: isVLMDirect)
        }

        let baseProvider: (any TranslationProvider)?
        if let slot = provider as? ModelSlotProvider {
            baseProvider = slot.inner
        } else {
            baseProvider = provider
        }

        if let base = baseProvider {
            if let acp = base as? ACPLocalAgentProvider {
                return .localCLIAccount(label: String(localized: "本地 CLI · \(acp.acpProviderID.shortLabel)"))
            }
            if base.id == "apple" {
                return .localModel
            }
            if let ollama = base as? OllamaProvider {
                return forEndpointURL(Defaults[ollama.baseURLKey], isVLMDirect: isVLMDirect)
            }
            if let lmStudio = base as? LMStudioProvider {
                return forEndpointURL(Defaults[lmStudio.baseURLKey], isVLMDirect: isVLMDirect)
            }
            if let openAI = base as? OpenAICompatibleProvider {
                return forEndpointURL(Defaults[openAI.baseURLKey], isVLMDirect: isVLMDirect)
            }
            if let anthropic = base as? AnthropicProvider {
                return forEndpointURL(Defaults[anthropic.baseURLKey], isVLMDirect: isVLMDirect)
            }
            if let deeplx = base as? DeepLXProvider {
                return forEndpointURL(Defaults[deeplx.baseURLKey], isVLMDirect: isVLMDirect)
            }
        }
        return isVLMDirect ? .vlmImageOutbound : .cloudLLM
    }
}

struct PrivacyBadgeView: View {
    let kind: PrivacyBadgeKind
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 3 : 3.5) {
            Image(systemName: kind.iconSystemName)
                .font(.system(size: compact ? 8.5 : 9, weight: .semibold))
            Text(compact ? kind.compactTitle : kind.title)
                .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: compact, vertical: false)
                .truncationMode(.tail)
        }
        .foregroundStyle(kind.foregroundColor)
        .padding(.horizontal, compact ? 5.5 : 6.5)
        .padding(.vertical, compact ? 1.5 : 2)
        .background(kind.backgroundColor, in: Capsule())
        .help(kind.title)
    }
}
