import AppKit
import Defaults
import SwiftUI

struct AboutSettingsView: View {
    enum SectionID: String, CaseIterable, Equatable, Sendable {
        case brandAndUpdate
        case officialConfig
        case openSourceCommunity
        case voluntarySponsor
        case originAndLicense
    }

    /// Feature flag for the one-click official cloud configuration card.
    /// Paused (`false`) until official channel provisioning is ready; re-enabling requires only flipping this flag.
    static let isOfficialConfigEnabled = false
    static let githubIconAssetName = "GitHub"
    static let sponsorSymbolName = "cup.and.saucer.fill"
    static let wechatSponsorQRAssetName = "SponsorQRWeChat"
    static let alipaySponsorQRAssetName = "SponsorQRAlipay"
    static let wechatSponsorIconAssetName = "SponsorIconWeChat"
    static let alipaySponsorIconAssetName = "SponsorIconAlipay"
    static let kofiSponsorBadgeAssetName = "SponsorKofiBadge"
    static let sponsorURL: URL = GitHubReleaseUpdateChecker.sponsorURL
    static let releasesPageURL: URL = GitHubReleaseUpdateChecker.releasesURL
    static let checkForUpdatesButtonTitle = String(localized: "检查更新")
    static let automaticChecksToggleTitle = String(localized: "自动检查更新")
    static let updateFrequencyLabelTitle = String(localized: "检查频率")
    static let secondaryReleaseNotesTitle = String(localized: "查看发布记录 / Releases")
    static let agplSummaryText = String(localized: "基于 cosZone/MoePeek（AGPL-3.0）演进，本客户端源码依 AGPL-3.0 继续开放。")
    static let telemetryPrivacyNoteTitle = String(localized: "为统计安装规模，每日发送一次匿名随机标识，不含任何硬件信息。")

    @MainActor
    static func isFrequencyPickerDisabled(updaterController: UpdaterController?) -> Bool {
        guard let updaterController else { return true }
        return !updaterController.automaticallyChecksForUpdates
    }

    static func automaticUpdateDescription(for frequency: UpdateCheckFrequency) -> String {
        switch frequency {
        case .hourly:
            return String(localized: "每小时自动检查并后台下载经 EdDSA 与代码签名校验的新版，确认后应用内就地安装。")
        case .daily:
            return String(localized: "每天自动检查并后台下载经 EdDSA 与代码签名校验的新版，确认后应用内就地安装。")
        case .weekly:
            return String(localized: "每周自动检查并后台下载经 EdDSA 与代码签名校验的新版，确认后应用内就地安装。")
        }
    }

    static var visibleSectionOrder: [SectionID] {
        var order: [SectionID] = [.brandAndUpdate]
        if isOfficialConfigEnabled {
            order.append(.officialConfig)
        }
        order.append(contentsOf: [.openSourceCommunity, .voluntarySponsor, .originAndLicense])
        return order
    }

    let updaterController: UpdaterController?
    let registry: TranslationProviderRegistry?

    @Default(.officialConfigStatus) private var officialStatus
    @State private var provisioner = OfficialConfigProvisioner.shared

    // One-click official config state
    @State private var configInput = ""
    @State private var isResolvingConfig = false
    @State private var configError: String?
    @State private var configSuccessBanner: String?
    @State private var pendingPreview: (manifest: OfficialConfigManifest, sourceHost: String)?

    init(
        updaterController: UpdaterController?,
        registry: TranslationProviderRegistry? = nil
    ) {
        self.updaterController = updaterController
        self.registry = registry
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                brandAndUpdateCard
                if Self.isOfficialConfigEnabled {
                    officialConfigCard
                }
                openSourceCommunityCard
                voluntarySponsorCard
                originAndLicenseCard
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(LightThemeTokens.subtleSurface)
        .onAppear {
            guard Self.isOfficialConfigEnabled else { return }
            consumeStagedDeepLinkIfPresent()
        }
        .onChange(of: provisioner.stagedInput) { _, _ in
            guard Self.isOfficialConfigEnabled else { return }
            consumeStagedDeepLinkIfPresent()
        }
    }

    // MARK: - 1. Brand, Version & In-Place Sparkle 2 Auto-Update

    private var automaticChecksBinding: Binding<Bool> {
        Binding(
            get: { updaterController?.automaticallyChecksForUpdates ?? true },
            set: { newValue in
                updaterController?.automaticallyChecksForUpdates = newValue
            }
        )
    }

    private var updateFrequencyBinding: Binding<UpdateCheckFrequency> {
        Binding(
            get: { updaterController?.updateCheckFrequency ?? .defaultFrequency },
            set: { newValue in
                updaterController?.updateCheckFrequency = newValue
            }
        )
    }

    private var isFrequencyDisabled: Bool {
        Self.isFrequencyPickerDisabled(updaterController: updaterController)
    }

    private var brandAndUpdateCard: some View {
        SettingsLightCard(spacing: 12, padding: 18, cornerRadius: 10) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("MoePeekPlus")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(LightThemeTokens.textPrimary)

                        Text("v\(appVersion) (\(buildNumber))")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(LightThemeTokens.subtleSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75))
                    }

                    Text(String(localized: "macOS 划词翻译、多视角 AI 解释与离线/自有网关 OCR 效率工作台"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }

                Spacer(minLength: 8)

                Button {
                    updaterController?.checkForUpdates()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(Self.checkForUpdatesButtonTitle)
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!(updaterController?.canCheckForUpdates ?? false))
            }

            SettingsLightDivider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Toggle(isOn: automaticChecksBinding) {
                        Text(Self.automaticChecksToggleTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(updaterController == nil)

                    Spacer(minLength: 8)

                    Button(Self.secondaryReleaseNotesTitle) {
                        NSWorkspace.shared.open(Self.releasesPageURL)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                }

                HStack(alignment: .center, spacing: 10) {
                    Text(Self.updateFrequencyLabelTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            isFrequencyDisabled ? LightThemeTokens.textTertiary : LightThemeTokens.textSecondary
                        )

                    Picker(Self.updateFrequencyLabelTitle, selection: updateFrequencyBinding) {
                        ForEach(UpdateCheckFrequency.allCases) { frequency in
                            Text(frequency.localizedTitle).tag(frequency)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(maxWidth: 210)
                    .disabled(isFrequencyDisabled)
                    .opacity(isFrequencyDisabled ? 0.55 : 1.0)

                    Spacer(minLength: 0)
                }

                Text(Self.automaticUpdateDescription(for: updaterController?.updateCheckFrequency ?? .defaultFrequency))
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(Self.telemetryPrivacyNoteTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 2. Official One-Click Configuration (Optional Channel Service, BYOK Always Free)

    private var officialConfigCard: some View {
        SettingsLightCard(spacing: 10, padding: 16, cornerRadius: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(LightThemeTokens.activePillText)
                    Text(String(localized: "⚡ 一键官方配置（免折腾云端通道）"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                }
                Spacer()
                Text(String(localized: "可选 · 客户端本体永久免费"))
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }

            Text(String(localized: "不想自己配置 API Key、OCR 或 TTS 网关时，可粘贴官方通行证兑换码、一键配置链接（moepeekplus://configure?...）或配置 JSON，确认后 1 秒自动配齐并随时可一键切回自带配置（BYOK）。"))
                .font(.system(size: 12))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let status = officialStatus {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(LightThemeTokens.localBadgeText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "已启用：\(status.planName)（来源：\(status.sourceHost)）"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        let parts = [
                            status.configuredLLM ? "AI / 翻译" : nil,
                            status.configuredOCR ? "高精度 OCR" : nil,
                            status.configuredTTS ? "云端 TTS" : nil,
                        ].compactMap { $0 }.joined(separator: " · ")
                        Text(String(localized: "已接管模块：\(parts)"))
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                    Spacer()
                    if let registry {
                        Button(String(localized: "还原自带配置 (BYOK)")) {
                            _ = provisioner.restoreBYOKBackup(registry: registry)
                            pendingPreview = nil
                            configError = nil
                            configSuccessBanner = String(localized: "已无损还原到原有自带配置（BYOK）。")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(LightThemeTokens.localBadgeBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            HStack(spacing: 8) {
                TextField(String(localized: "粘贴兑换码、https:// 配置地址、moepeekplus://configure?... 或 JSON"), text: $configInput)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()

                Button {
                    resolvePendingConfig()
                } label: {
                    if isResolvingConfig {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(String(localized: "解析预览"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isResolvingConfig || configInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let preview = pendingPreview {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(localized: "待确认配置：\(preview.manifest.planName)"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(LightThemeTokens.textPrimary)
                        Spacer()
                        Text(String(localized: "来源：\(preview.sourceHost)"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }

                    ForEach(preview.manifest.summaryLines, id: \.self) { line in
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(LightThemeTokens.activePillText)
                            Text(line)
                                .font(.system(size: 11.5))
                                .foregroundStyle(LightThemeTokens.textPrimary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(String(localized: "确认应用官方配置")) {
                            guard let registry else { return }
                            _ = provisioner.applyManifest(
                                preview.manifest,
                                sourceHost: preview.sourceHost,
                                registry: registry
                            )
                            pendingPreview = nil
                            configInput = ""
                            configError = nil
                            configSuccessBanner = String(localized: "官方配置已写入并自动备份原有 BYOK 路由，随时可一键还原。")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(registry == nil)

                        Button(String(localized: "取消")) {
                            pendingPreview = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                )
            }

            if let configError {
                Text(configError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.errorText)
            }

            if let configSuccessBanner {
                Text(configSuccessBanner)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.localBadgeText)
            }
        }
    }

    // MARK: - 3. Open Source Community

    private var openSourceCommunityCard: some View {
        SettingsLightCard(spacing: 10, padding: 16, cornerRadius: 10) {
            Text(String(localized: "开源社区"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text(String(localized: "MoePeekPlus 客户端永久开源免费、无功能付费墙、无弹窗打扰。如果你喜欢这款工具，欢迎前往 GitHub 点个 Star 或反馈使用建议。"))
                .font(.system(size: 12))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(GitHubReleaseUpdateChecker.repositoryURL)
                } label: {
                    HStack(spacing: 5) {
                        Image(Self.githubIconAssetName)
                            .renderingMode(.template)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 13, height: 13)
                        Text(String(localized: "GitHub 仓库"))
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    NSWorkspace.shared.open(GitHubReleaseUpdateChecker.issuesURL)
                } label: {
                    Label(String(localized: "提交反馈"), systemImage: "ladybug")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - 4. Voluntary Sponsorship (Standalone Section)

    private var voluntarySponsorCard: some View {
        SettingsLightCard(spacing: 12, padding: 16, cornerRadius: 10) {
            HStack(spacing: 6) {
                Image(systemName: Self.sponsorSymbolName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Text(String(localized: "支持开发 / 自愿打赏"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                Spacer()
                Text(String(localized: "完全自愿"))
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }

            Text(String(localized: "如果 MoePeekPlus 帮到了你，欢迎请作者喝杯咖啡支持持续维护；不打赏也可完整使用全部功能。"))
                .font(.system(size: 12))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                sponsorQRCodeTile(
                    title: String(localized: "微信赞赏"),
                    assetName: Self.wechatSponsorQRAssetName,
                    iconAssetName: Self.wechatSponsorIconAssetName
                )
                sponsorQRCodeTile(
                    title: String(localized: "支付宝赞赏"),
                    assetName: Self.alipaySponsorQRAssetName,
                    iconAssetName: Self.alipaySponsorIconAssetName
                )
            }

            SettingsLightDivider()

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "海外 / 国际赞助"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Text(String(localized: "通过支持页使用 Ko-fi（PayPal / 信用卡）赞助"))
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                }

                Spacer(minLength: 8)

                Button {
                    NSWorkspace.shared.open(Self.sponsorURL)
                } label: {
                    Image(Self.kofiSponsorBadgeAssetName)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: "通过 Ko-fi 赞助")))
                .help(Self.sponsorURL.absoluteString)
            }
        }
    }

    private func sponsorQRCodeTile(
        title: String,
        assetName: String,
        iconAssetName: String
    ) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(iconAssetName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 13, height: 13)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
            }

            Image(assetName)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 148, maxHeight: 166)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
        )
    }

    // MARK: - 5. Origin & AGPL-3.0 Compliance

    private var originAndLicenseCard: some View {
        SettingsLightCard(spacing: 6, padding: 16, cornerRadius: 10) {
            Text(String(localized: "开源协议与起源致谢（AGPL-3.0）"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text(Self.agplSummaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button(String(localized: "查看上游原项目 (cosZone/MoePeek)")) {
                    NSWorkspace.shared.open(GitHubReleaseUpdateChecker.upstreamRepositoryURL)
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))

                Spacer()

                Text("Copyright © 2025-2026 MoePeekPlus · AGPL-3.0")
                    .font(.system(size: 11))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }
        }
    }

    // MARK: - Actions

    private func consumeStagedDeepLinkIfPresent() {
        if let staged = provisioner.stagedInput, !staged.isEmpty {
            configInput = staged
            provisioner.stagedInput = nil
            resolvePendingConfig()
        }
    }

    private func resolvePendingConfig() {
        let input = configInput
        isResolvingConfig = true
        configError = nil
        configSuccessBanner = nil
        pendingPreview = nil
        Task { @MainActor in
            defer { isResolvingConfig = false }
            do {
                let resolved = try await OfficialConfigProvisioner.resolveManifest(from: input)
                pendingPreview = resolved
            } catch {
                configError = error.localizedDescription
            }
        }
    }
}
