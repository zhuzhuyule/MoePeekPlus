import Defaults
import Foundation
import Sparkle

/// Sparkle 2 delegate proxy enforcing MoePeekPlus's strict feed allowlist so the app
/// can never contact upstream `cosZone/MoePeek` or non-HTTPS appcast endpoints.
private final class SparkleUpdaterDelegateProxy: NSObject, SPUUpdaterDelegate, @unchecked Sendable {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UpdaterController.allowedFeedURLString
    }
}

/// User-configurable Sparkle 2 automatic update check cadence (`SUScheduledCheckInterval` in seconds).
enum UpdateCheckFrequency: TimeInterval, CaseIterable, Identifiable, Sendable {
    case hourly = 3_600
    case daily = 86_400
    case weekly = 604_800

    static let defaultFrequency: UpdateCheckFrequency = .weekly

    var id: TimeInterval { rawValue }

    var localizedTitle: String {
        switch self {
        case .hourly:
            return String(localized: "每小时")
        case .daily:
            return String(localized: "每天")
        case .weekly:
            return String(localized: "每周")
        }
    }

    /// Maps an arbitrary persisted interval (in seconds) onto the closest supported cadence.
    static func matching(interval: TimeInterval) -> UpdateCheckFrequency {
        if let exact = UpdateCheckFrequency(rawValue: interval) {
            return exact
        }
        guard interval > 0 else { return defaultFrequency }
        if interval <= hourly.rawValue {
            return .hourly
        }
        if interval <= daily.rawValue {
            return .daily
        }
        return .weekly
    }
}

/// In-place macOS auto-update controller backed by Sparkle 2 (`SPUStandardUpdaterController`).
///
/// Defaults:
/// - Automatic weekly background checks (`SUScheduledCheckInterval = 604800`, configurable to hourly/daily/weekly)
/// - Automatic download of verified updates (`automaticallyDownloadsUpdates = true`)
/// - Standard Sparkle confirmation before replacing the app bundle and relaunching
/// - Automatically disabled during unit test runs (`XCTestConfigurationFilePath`) or when `startUpdater == false`
@Observable
@MainActor
final class UpdaterController {
    static let allowedFeedURLString = "https://github.com/zhuzhuyule/MoePeekPlus/releases/latest/download/appcast.xml"
    static let allowedFeedURL = URL(string: allowedFeedURLString)!
    static let defaultScheduledCheckInterval: TimeInterval = UpdateCheckFrequency.defaultFrequency.rawValue
    static let scheduledCheckIntervalDefaultsKey = "SUScheduledCheckInterval"

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Strict feed URL allowlist: requires HTTPS, forbids upstream `cosZone/MoePeek`,
    /// and only permits MoePeekPlus's official GitHub Releases appcast URL.
    static func isAllowedFeedURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.localizedCaseInsensitiveContains("coszone"),
              !trimmed.localizedCaseInsensitiveContains("/moepeek/"),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https"
        else {
            return false
        }
        return trimmed == allowedFeedURLString
    }

    /// Returns the candidate URL only if it passes `isAllowedFeedURL(_:)`, otherwise falls back to `allowedFeedURLString`.
    static func sanitizedFeedURLString(from candidate: String?) -> String {
        guard let candidate, isAllowedFeedURL(candidate) else {
            return allowedFeedURLString
        }
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let isUpdatesEnabled: Bool
    private(set) var canCheckForUpdates: Bool
    private(set) var isUpdaterStarted: Bool
    private(set) var checkForUpdatesCount: Int = 0

    var automaticallyChecksForUpdates: Bool {
        didSet {
            sparkleController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        didSet {
            sparkleController?.updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        }
    }

    var updateCheckFrequency: UpdateCheckFrequency {
        didSet {
            userDefaults.set(updateCheckFrequency.rawValue, forKey: Self.scheduledCheckIntervalDefaultsKey)
            sparkleController?.updater.updateCheckInterval = updateCheckFrequency.rawValue
        }
    }

    var feedURLString: String {
        Self.sanitizedFeedURLString(from: sparkleController?.updater.feedURL?.absoluteString)
    }

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let delegateProxy = SparkleUpdaterDelegateProxy()
    @ObservationIgnored private let sparkleController: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private let onCheckForUpdatesForTesting: (@MainActor () -> Void)?

    init(
        startUpdater: Bool? = nil,
        userDefaults: UserDefaults = .standard,
        onCheckForUpdatesForTesting: (@MainActor () -> Void)? = nil
    ) {
        let shouldStart = startUpdater ?? !Self.isRunningUnitTests
        self.userDefaults = userDefaults
        self.onCheckForUpdatesForTesting = onCheckForUpdatesForTesting
        self.isUpdatesEnabled = true

        let storedInterval = userDefaults.object(forKey: Self.scheduledCheckIntervalDefaultsKey) != nil
            ? userDefaults.double(forKey: Self.scheduledCheckIntervalDefaultsKey)
            : nil

        if shouldStart {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: delegateProxy,
                userDriverDelegate: nil
            )
            let resolvedFrequency = UpdateCheckFrequency.matching(
                interval: storedInterval ?? controller.updater.updateCheckInterval
            )
            controller.updater.automaticallyDownloadsUpdates = true
            controller.updater.updateCheckInterval = resolvedFrequency.rawValue
            self.sparkleController = controller
            self.isUpdaterStarted = true
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
            self.automaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates
            self.updateCheckFrequency = resolvedFrequency

            self.canCheckObservation = controller.updater.observe(
                \.canCheckForUpdates,
                options: [.initial, .new]
            ) { [weak self] updater, _ in
                let canCheck = updater.canCheckForUpdates
                Task { @MainActor [weak self] in
                    self?.canCheckForUpdates = canCheck
                }
            }
        } else {
            self.sparkleController = nil
            self.isUpdaterStarted = false
            self.canCheckForUpdates = true
            self.automaticallyChecksForUpdates = true
            self.automaticallyDownloadsUpdates = true
            self.updateCheckFrequency = storedInterval.map(UpdateCheckFrequency.matching(interval:))
                ?? .defaultFrequency
        }
    }

    deinit {
        canCheckObservation?.invalidate()
    }

    func checkForUpdates() {
        checkForUpdatesCount += 1
        if let sparkleController {
            sparkleController.checkForUpdates(nil)
        } else {
            onCheckForUpdatesForTesting?()
        }
    }
}

// MARK: - GitHub Repository Constants & SemVer Comparison Utility

enum GitHubReleaseUpdateChecker {
    static let repoSlug = "zhuzhuyule/MoePeekPlus"
    static let repositoryURL = URL(string: "https://github.com/zhuzhuyule/MoePeekPlus")!
    static let releasesURL = URL(string: "https://github.com/zhuzhuyule/MoePeekPlus/releases")!
    static let issuesURL = URL(string: "https://github.com/zhuzhuyule/MoePeekPlus/issues")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/zhuzhuyule/MoePeekPlus/releases/latest")!
    static let sponsorURL = URL(string: "https://support.ause.cc/?product=moepeekplus")!
    static let upstreamRepositoryURL = URL(string: "https://github.com/cosZone/MoePeek")!

    enum CheckResult: Equatable, Sendable {
        case upToDate(currentVersion: String)
        case updateAvailable(latestVersion: String, releaseURL: URL, releaseNotes: String?)
        case noPublicReleaseYet(currentVersion: String)
        case failed(message: String)
    }

    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let htmlUrl: String
        let body: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlUrl = "html_url"
            case body
        }
    }

    /// Compares two SemVer-like strings (stripping leading `v`/`V` and pre-release suffixes).
    static func isVersion(_ remote: String, newerThan current: String) -> Bool {
        let parse: (String) -> [Int] = { raw in
            let cleaned = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
                .split(separator: "-", maxSplits: 1)
                .first
                .map(String.init) ?? ""
            let parts = cleaned.split(separator: ".").compactMap { Int($0) }
            return parts.isEmpty ? [0] : parts
        }
        let r = parse(remote)
        let c = parse(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }

    static func checkLatestRelease(
        currentVersion: String,
        fetcher: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil
    ) async -> CheckResult {
        var request = URLRequest(url: latestReleaseAPIURL)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MoePeekPlus/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let data: Data
            let response: HTTPURLResponse
            if let fetcher {
                (data, response) = try await fetcher(request)
            } else {
                let (rawData, rawResp) = try await URLSession.shared.data(for: request)
                guard let http = rawResp as? HTTPURLResponse else {
                    return .failed(message: String(localized: "无法解析 GitHub 响应。"))
                }
                data = rawData
                response = http
            }

            if response.statusCode == 404 {
                return .noPublicReleaseYet(currentVersion: currentVersion)
            }
            guard (200...299).contains(response.statusCode) else {
                return .failed(message: String(localized: "GitHub 返回 HTTP \(response.statusCode)，请稍后重试。"))
            }

            let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
            let remoteVersion = payload.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remoteVersion.isEmpty else {
                return .upToDate(currentVersion: currentVersion)
            }

            if isVersion(remoteVersion, newerThan: currentVersion) {
                let url = URL(string: payload.htmlUrl).flatMap { LocalMicroDataDetector.isSafeWebURL($0) ? $0 : nil }
                    ?? releasesURL
                return .updateAvailable(
                    latestVersion: remoteVersion,
                    releaseURL: url,
                    releaseNotes: payload.body
                )
            }
            return .upToDate(currentVersion: currentVersion)
        } catch {
            return .failed(message: String(localized: "检查更新失败：\(error.localizedDescription)"))
        }
    }
}

// MARK: - Official One-Click Configuration Provisioner (BYOK Safe + 1-Click Rollback)

/// Structured manifest delivered by an official MoePeekPlus channel endpoint or redemption card.
struct OfficialConfigManifest: Codable, Equatable, Sendable {
    struct LLMConfig: Codable, Equatable, Sendable {
        let baseURL: String
        let apiKey: String
        let fastModel: String
        let advancedModel: String?
        let visionModel: String?
    }

    struct OCRConfig: Codable, Equatable, Sendable {
        let endpointURL: String
        let apiKey: String?
    }

    struct TTSConfig: Codable, Equatable, Sendable {
        let baseURL: String
        let apiKey: String?
        let model: String?
        let voice: String?
    }

    let schemaVersion: Int
    let planName: String
    let providerLabel: String?
    let llm: LLMConfig?
    let ocr: OCRConfig?
    let tts: TTSConfig?

    var effectiveProviderLabel: String {
        let trimmed = (providerLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "MoePeekPlus 官方通道") : trimmed
    }

    var summaryLines: [String] {
        var lines: [String] = []
        if let llm {
            var models = [llm.fastModel]
            if let adv = llm.advancedModel, !adv.isEmpty, adv != llm.fastModel { models.append(adv) }
            if let vis = llm.visionModel, !vis.isEmpty { models.append("视觉: \(vis)") }
            lines.append("翻译 / AI 模型（\(effectiveProviderLabel)）：\(models.joined(separator: " · "))")
        }
        if let ocr {
            let host = URL(string: ocr.endpointURL)?.host ?? ocr.endpointURL
            lines.append("高精度 OCR 网关：\(host)")
        }
        if let tts {
            let host = URL(string: tts.baseURL)?.host ?? tts.baseURL
            let voice = (tts.voice ?? "").isEmpty ? "默认音色" : (tts.voice ?? "")
            lines.append("云端 TTS 语音：\(host)（\(voice)）")
        }
        return lines
    }
}

/// Non-secret metadata persisted while an official one-click configuration is active.
struct OfficialConfigStatus: Codable, Equatable, Sendable, Defaults.Serializable {
    let planName: String
    let providerLabel: String
    let sourceHost: String
    let appliedAt: Date
    let configuredLLM: Bool
    let configuredOCR: Bool
    let configuredTTS: Bool
}

/// Non-secret snapshot of the user's original BYOK routing settings so 1-click rollback restores cleanly.
struct OfficialConfigBYOKBackup: Codable, Equatable, Sendable, Defaults.Serializable {
    let enabledProviders: [String]
    let providerOrder: [String]
    let modelRouteFast: ModelRouteTarget?
    let modelRouteAdvanced: ModelRouteTarget?
    let modelRouteTranslation: ModelRouteTarget?
    let modelRouteTranslationInheritPrimary: Bool
    let modelRouteVision: ModelRouteTarget?
    let ocrRoutingStrategy: OCRRoutingStrategy
    let ocrGatewayPreset: OCRGatewayPreset
    let ocrGatewayCustomURL: String
    let ttsProvider: String
    let ttsOpenAIBaseURL: String
    let ttsOpenAIModel: String
    let ttsOpenAIVoice: String
}

/// Parsed deep-link payload from `moepeekplus://configure?...`
struct OfficialConfigDeepLink: Equatable, Sendable {
    let endpointURL: URL?
    let token: String?

    var displayInput: String {
        if let endpointURL, let token, !token.isEmpty {
            var comps = URLComponents(string: "moepeekplus://configure")!
            comps.queryItems = [
                URLQueryItem(name: "endpoint", value: endpointURL.absoluteString),
                URLQueryItem(name: "token", value: token),
            ]
            return comps.string ?? endpointURL.absoluteString
        }
        if let endpointURL { return endpointURL.absoluteString }
        return token ?? ""
    }
}

enum OfficialConfigError: LocalizedError, Equatable, Sendable {
    case emptyInput
    case insecureOrPrivateEndpoint
    case invalidManifest(String)
    case networkFailure(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return String(localized: "请先粘贴官方配置链接、兑换码或配置 JSON。")
        case .insecureOrPrivateEndpoint:
            return String(localized: "安全拦截：官方配置接口必须使用公网 HTTPS 地址，不允许明文 HTTP 或本地/内网地址。")
        case let .invalidManifest(reason):
            return String(localized: "配置内容无效：\(reason)")
        case let .networkFailure(reason):
            return String(localized: "拉取官方配置失败：\(reason)")
        }
    }
}

/// Handles `moepeekplus://configure?...` routing, strict HTTPS manifest loading, explicit confirmation staging,
/// Keychain secret installation, and lossless 1-click rollback to user BYOK settings.
@Observable
@MainActor
final class OfficialConfigProvisioner {
    static let shared = OfficialConfigProvisioner()
    static let officialProviderID = "custom_official_moepeekplus"
    static let defaultProvisioningEndpoint = URL(string: "https://peek.ause.cc/api/v1/provision")!

    /// Staged deep-link or user input waiting for explicit confirmation inside Settings → About.
    var stagedInput: String?

    /// Parses `moepeekplus://configure?endpoint=<https_url>&token=<code_or_token>` or `?url=<https_url>` or `?token=<code>`.
    static func parseDeepLink(_ url: URL) -> OfficialConfigDeepLink? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "moepeekplus" || scheme == "mopeekplus",
              url.host?.lowercased() == "configure"
        else { return nil }

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let endpointRaw = items.first(where: { $0.name == "endpoint" || $0.name == "url" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenRaw = items.first(where: { $0.name == "token" || $0.name == "code" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let endpointURL = endpointRaw.flatMap { URL(string: $0) }
        let token = (tokenRaw?.isEmpty == false) ? tokenRaw : nil
        guard endpointURL != nil || token != nil else { return nil }
        return OfficialConfigDeepLink(endpointURL: endpointURL, token: token)
    }

    /// Strict SSRF / transport guard for remote official provisioning URLs:
    /// requires `https://` and rejects localhost, loopback, `.local`, RFC1918 LAN, and Tailscale CGNAT.
    static func isAllowedProvisioningURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty,
              host.contains(".")
        else { return false }
        return !ProviderEndpointURL.isLocalOrPrivateNetwork(url.absoluteString)
    }

    func stageIncomingDeepLink(_ link: OfficialConfigDeepLink) {
        stagedInput = link.displayInput
    }

    /// Resolves raw user input (JSON manifest, `moepeekplus://configure?...` link, `https://...` manifest URL,
    /// or bare redemption token) into a validated `OfficialConfigManifest` + source host label for preview.
    static func resolveManifest(
        from rawInput: String,
        fetcher: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil
    ) async throws -> (manifest: OfficialConfigManifest, sourceHost: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OfficialConfigError.emptyInput }

        // 1. Direct JSON manifest paste (great for offline / Afdian card delivery)
        if trimmed.hasPrefix("{") {
            let manifest = try decodeAndValidateManifest(Data(trimmed.utf8))
            return (manifest, String(localized: "本地 JSON 导入"))
        }

        // 2. Deep link (`moepeekplus://configure?...`) or direct HTTPS URL or bare redemption token
        let targetURL: URL
        let token: String?

        if let url = URL(string: trimmed), let deepLink = parseDeepLink(url) {
            targetURL = deepLink.endpointURL ?? defaultProvisioningEndpoint
            token = deepLink.token
        } else if let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
        {
            targetURL = url
            token = nil
        } else {
            // Bare redemption code (e.g. `MPP-XXXX-XXXX`)
            targetURL = defaultProvisioningEndpoint
            token = trimmed
        }

        guard isAllowedProvisioningURL(targetURL) else {
            throw OfficialConfigError.insecureOrPrivateEndpoint
        }

        var request = URLRequest(url: targetURL)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["token": token])
        } else {
            request.httpMethod = "GET"
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            if let fetcher {
                (data, response) = try await fetcher(request)
            } else {
                let (rawData, rawResp) = try await URLSession.shared.data(for: request)
                guard let http = rawResp as? HTTPURLResponse else {
                    throw OfficialConfigError.networkFailure(String(localized: "无效的服务器响应"))
                }
                data = rawData
                response = http
            }
        } catch let err as OfficialConfigError {
            throw err
        } catch {
            throw OfficialConfigError.networkFailure(error.localizedDescription)
        }

        guard (200...299).contains(response.statusCode) else {
            throw OfficialConfigError.networkFailure("HTTP \(response.statusCode)")
        }

        let manifest = try decodeAndValidateManifest(data)
        return (manifest, targetURL.host ?? targetURL.absoluteString)
    }

    static func decodeAndValidateManifest(_ data: Data) throws -> OfficialConfigManifest {
        let manifest: OfficialConfigManifest
        do {
            manifest = try JSONDecoder().decode(OfficialConfigManifest.self, from: data)
        } catch {
            throw OfficialConfigError.invalidManifest(String(localized: "JSON 格式不符合官方配置规范"))
        }

        guard manifest.schemaVersion == 1 else {
            throw OfficialConfigError.invalidManifest(String(localized: "不支持的配置协议版本 v\(manifest.schemaVersion)"))
        }
        guard manifest.llm != nil || manifest.ocr != nil || manifest.tts != nil else {
            throw OfficialConfigError.invalidManifest(String(localized: "至少需包含 LLM、OCR 或 TTS 其中一项配置"))
        }

        if let llm = manifest.llm {
            guard let url = URL(string: llm.baseURL), isAllowedProvisioningURL(url) else {
                throw OfficialConfigError.insecureOrPrivateEndpoint
            }
            guard !llm.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !llm.fastModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw OfficialConfigError.invalidManifest(String(localized: "LLM 配置缺少 API Key 或默认模型"))
            }
        }
        if let ocr = manifest.ocr {
            guard let url = URL(string: ocr.endpointURL), isAllowedProvisioningURL(url) else {
                throw OfficialConfigError.insecureOrPrivateEndpoint
            }
        }
        if let tts = manifest.tts {
            guard let url = URL(string: tts.baseURL), isAllowedProvisioningURL(url) else {
                throw OfficialConfigError.insecureOrPrivateEndpoint
            }
        }
        return manifest
    }

    /// Snapshots existing BYOK settings (once) and writes the confirmed official manifest into Defaults + Keychain.
    @discardableResult
    func applyManifest(
        _ manifest: OfficialConfigManifest,
        sourceHost: String,
        registry: TranslationProviderRegistry
    ) -> OfficialConfigStatus {
        if Defaults[.officialConfigBYOKBackup] == nil {
            Defaults[.officialConfigBYOKBackup] = OfficialConfigBYOKBackup(
                enabledProviders: Array(Defaults[.enabledProviders]).sorted(),
                providerOrder: Defaults[.providerOrder],
                modelRouteFast: Defaults[.modelRouteFast],
                modelRouteAdvanced: Defaults[.modelRouteAdvanced],
                modelRouteTranslation: Defaults[.modelRouteTranslation],
                modelRouteTranslationInheritPrimary: Defaults[.modelRouteTranslationInheritPrimary],
                modelRouteVision: Defaults[.modelRouteVision],
                ocrRoutingStrategy: Defaults[.ocrRoutingStrategy],
                ocrGatewayPreset: Defaults[.ocrGatewayPreset],
                ocrGatewayCustomURL: Defaults[.ocrGatewayCustomURL],
                ttsProvider: Defaults[.ttsProvider],
                ttsOpenAIBaseURL: Defaults[.ttsOpenAIBaseURL],
                ttsOpenAIModel: Defaults[.ttsOpenAIModel],
                ttsOpenAIVoice: Defaults[.ttsOpenAIVoice]
            )
        }

        if let llm = manifest.llm {
            // Replace previous official provider cleanly without touching any user BYOK provider
            if registry.providers.contains(where: { $0.id == Self.officialProviderID })
                || Defaults[.customProviders].contains(where: { $0.id == Self.officialProviderID })
            {
                registry.removeCustomProvider(id: Self.officialProviderID)
            }
            let supportsVision = (llm.visionModel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            let def = CustomProviderDefinition(
                id: Self.officialProviderID,
                name: manifest.effectiveProviderLabel,
                defaultBaseURL: llm.baseURL,
                defaultModel: llm.fastModel,
                supportsVision: supportsVision
            )
            registry.addCustomProvider(def)
            if let provider = registry.provider(withID: Self.officialProviderID) as? OpenAICompatibleProvider {
                Defaults[provider.baseURLKey] = llm.baseURL
                Defaults[provider.modelKey] = llm.fastModel
                Defaults[provider.supportsVisionKey] = supportsVision
                provider.setAPIKey(llm.apiKey)
            }
            var enabled = Defaults[.enabledProviders]
            enabled.insert(Self.officialProviderID)
            Defaults[.enabledProviders] = enabled

            var order = Defaults[.providerOrder].filter { $0 != Self.officialProviderID }
            order.insert(Self.officialProviderID, at: 0)
            Defaults[.providerOrder] = order

            Defaults[.modelRouteFast] = ModelRouteTarget(
                providerID: Self.officialProviderID,
                modelOverride: llm.fastModel
            )
            let advModel = (llm.advancedModel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? llm.fastModel
            Defaults[.modelRouteAdvanced] = ModelRouteTarget(
                providerID: Self.officialProviderID,
                modelOverride: advModel
            )
            Defaults[.modelRouteTranslationInheritPrimary] = true
            if let vis = llm.visionModel?.trimmingCharacters(in: .whitespacesAndNewlines), !vis.isEmpty {
                Defaults[.modelRouteVision] = ModelRouteTarget(
                    providerID: Self.officialProviderID,
                    modelOverride: vis
                )
            }
        }

        if let ocr = manifest.ocr {
            Defaults[.ocrRoutingStrategy] = .gatewayFirst
            Defaults[.ocrGatewayPreset] = .custom
            Defaults[.ocrGatewayCustomURL] = ocr.endpointURL
            if let key = ocr.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                KeychainSecretStore.shared.setSecret(key, forKey: KeychainSecretStore.ocrGatewayTokenAccount)
            }
        }

        if let tts = manifest.tts {
            Defaults[.ttsProvider] = OpenAICompatibleTTSProvider.providerID
            Defaults[.ttsOpenAIBaseURL] = tts.baseURL
            if let model = tts.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                Defaults[.ttsOpenAIModel] = model
            }
            if let voice = tts.voice?.trimmingCharacters(in: .whitespacesAndNewlines), !voice.isEmpty {
                Defaults[.ttsOpenAIVoice] = voice
            }
            if let key = tts.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                KeychainSecretStore.shared.setSecret(key, forKey: KeychainSecretStore.openAITTSAPIKeyAccount)
            }
        }

        let status = OfficialConfigStatus(
            planName: manifest.planName,
            providerLabel: manifest.effectiveProviderLabel,
            sourceHost: sourceHost,
            appliedAt: Date(),
            configuredLLM: manifest.llm != nil,
            configuredOCR: manifest.ocr != nil,
            configuredTTS: manifest.tts != nil
        )
        Defaults[.officialConfigStatus] = status
        stagedInput = nil
        return status
    }

    /// Removes the official channel provider and restores the user's original BYOK routing snapshot.
    @discardableResult
    func restoreBYOKBackup(registry: TranslationProviderRegistry) -> Bool {
        if registry.providers.contains(where: { $0.id == Self.officialProviderID })
            || Defaults[.customProviders].contains(where: { $0.id == Self.officialProviderID })
        {
            registry.removeCustomProvider(id: Self.officialProviderID)
        }

        if let backup = Defaults[.officialConfigBYOKBackup] {
            Defaults[.enabledProviders] = Set(backup.enabledProviders)
            Defaults[.providerOrder] = backup.providerOrder
            Defaults[.modelRouteFast] = backup.modelRouteFast
            Defaults[.modelRouteAdvanced] = backup.modelRouteAdvanced
            Defaults[.modelRouteTranslation] = backup.modelRouteTranslation
            Defaults[.modelRouteTranslationInheritPrimary] = backup.modelRouteTranslationInheritPrimary
            Defaults[.modelRouteVision] = backup.modelRouteVision
            Defaults[.ocrRoutingStrategy] = backup.ocrRoutingStrategy
            Defaults[.ocrGatewayPreset] = backup.ocrGatewayPreset
            Defaults[.ocrGatewayCustomURL] = backup.ocrGatewayCustomURL
            Defaults[.ttsProvider] = backup.ttsProvider
            Defaults[.ttsOpenAIBaseURL] = backup.ttsOpenAIBaseURL
            Defaults[.ttsOpenAIModel] = backup.ttsOpenAIModel
            Defaults[.ttsOpenAIVoice] = backup.ttsOpenAIVoice
        }

        Defaults[.officialConfigStatus] = nil
        Defaults[.officialConfigBYOKBackup] = nil
        stagedInput = nil
        return true
    }
}
