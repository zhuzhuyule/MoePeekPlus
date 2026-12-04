import AppKit
import Defaults
import SwiftUI

enum AskResultViewIdentifier {
    static let summaryCopyButton = "AskSummaryCopyButton"
    static func turnCopyButton(id: UUID) -> String {
        "AskTurnCopyButton-\(id.uuidString)"
    }
}

/// Ephemeral Ask slot view:
/// - Screenshot mode top segmented switcher: `[文本 · OCR→LLM | 👁 VLM 直识原图]` + `36×26pt` thumbnail
/// - Non-vision 3-way fallback guard card (0 network calls)
/// - Auto 3–5 bullet summary + ephemeral follow-up Q&A turns
/// - Fixed bottom `36pt` single-line follow-up input with Enter submit & `[⏹ 停止]`
struct AskResultView: View {
    let coordinator: TranslationCoordinator
    let onCopy: () -> Void
    let onOpenSettings: () -> Void
    var onShowCopyToast: ((String) -> Void)? = nil
    var onCopyText: ((String) -> Bool)? = nil

    @State private var followUpText: String = ""
    @Default(.popupFontSize) private var fontSize
    @Default(.popupFontName) private var fontName

    var body: some View {
        VStack(spacing: 0) {
            if let screenshot = coordinator.capturedScreenshot {
                screenshotModeBar(screenshot: screenshot)
                Divider()
                    .padding(.horizontal, 12)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let guardState = coordinator.visionGuardState {
                            visionGuardCard(guardState)
                        } else if coordinator.smartDecision?.suggestVLMDirect == true,
                                  coordinator.capturedScreenshot != nil,
                                  coordinator.askInputMode != .vlmDirect,
                                  coordinator.askSummaryState == .idle
                        {
                            smartVLMConfirmCard
                        } else if !(coordinator.askSummaryState == .idle && !coordinator.askTurns.isEmpty) {
                            summaryCard
                        }

                        ForEach(coordinator.askTurns) { turn in
                            turnCard(turn)
                                .id(turn.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .refinedPopupScrollbar(bottomInset: 4)
                    .background {
                        GeometryReader { geometry in
                            Color.clear
                                .preference(
                                    key: PopupResultLayoutPreferenceKey.self,
                                    value: PopupResultLayout(contentHeight: geometry.size.height)
                                )
                        }
                    }
                }
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: PopupResultLayoutPreferenceKey.self,
                                value: PopupResultLayout(viewportHeight: geometry.size.height)
                            )
                    }
                }
                .onChange(of: coordinator.askTurns.count) { _, _ in
                    if let lastID = coordinator.askTurns.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()
                .padding(.horizontal, 12)

            followUpInputBar
        }
    }

    // MARK: - Screenshot Mode Bar (OCR->LLM vs VLM Direct)

    private func screenshotModeBar(screenshot: CapturedScreenshot) -> some View {
        HStack(spacing: 8) {
            if let nsImage = screenshot.makeNSImage() {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 36, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
            }

            HStack(spacing: 2) {
                modeSegmentButton(
                    title: "文本 · OCR→LLM",
                    icon: "doc.text",
                    isSelected: coordinator.askInputMode == .ocrToLLM
                ) {
                    coordinator.setAskInputMode(.ocrToLLM)
                }

                modeSegmentButton(
                    title: "VLM 直识原图",
                    icon: "eye",
                    isSelected: coordinator.askInputMode == .vlmDirect
                ) {
                    coordinator.setAskInputMode(.vlmDirect)
                }
            }
            .padding(2)
            .background(LightThemeTokens.cardBorder.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .focusEffectDisabled()
    }

    private func modeSegmentButton(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? LightThemeTokens.cardBackground : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? LightThemeTokens.activePillBorder : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .background { InteractiveMarker() }
    }

    // MARK: - Non-Vision 3-Way Fallback Guard Card (0 Network Calls)

    private func visionGuardCard(_ state: TranslationCoordinator.VisionGuardState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前模型不支持原图直识（未发送网络请求）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    Text("模型 \(state.currentProviderName) · \(state.currentModelID) 为纯文本模型，请切换支持视觉的 VLM 或使用 OCR 文本模式。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
            }

            // 3-way fallback actions
            VStack(alignment: .leading, spacing: 6) {
                if !state.availableVisionProviders.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(state.availableVisionProviders.prefix(2)) { candidate in
                            Button {
                                coordinator.selectVisionProvider(id: candidate.providerID)
                            } label: {
                                Label("切换 \(candidate.modelID)", systemImage: "eye.fill")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LightThemeTokens.pinnedAccent)
                            .controlSize(.small)
                        }
                    }
                }

                HStack(spacing: 8) {
                    if state.hasOCRText {
                        Button {
                            coordinator.setAskInputMode(.ocrToLLM)
                        } label: {
                            Label("切回 OCR→LLM 文本模式", systemImage: "doc.text")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        onOpenSettings()
                    } label: {
                        Label("打开设置配置视觉模型", systemImage: "gearshape")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LightThemeTokens.fallbackBannerBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
        )
    }

    // MARK: - Summary Card

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: coordinator.askInputMode == .vlmDirect ? "eye.fill" : "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)

                Text(coordinator.askInputMode == .vlmDirect ? "VLM 截图要点" : "要点摘要")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                PrivacyBadgeView(kind: coordinator.askPrivacyBadgeKind)

                if !coordinator.askModelName.isEmpty {
                    Text(coordinator.askModelName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                ModelTierToggleView(activeTier: coordinator.askTier) { tier in
                    coordinator.switchAskTier(tier)
                }

                if !coordinator.askSummaryState.isStreaming {
                    Button {
                        coordinator.startAskSummary(forceRefresh: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "重新生成摘要"))
                    .background { InteractiveMarker() }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .focusEffectDisabled()

            if let notice = coordinator.tierFallbackNotice, !notice.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                    Text(notice)
                        .font(.system(size: 10.5))
                        .lineLimit(2)
                }
                .foregroundStyle(LightThemeTokens.fallbackBannerText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.fallbackBannerBackground)
            }

            Divider()
                .padding(.horizontal, 10)

            Group {
                switch coordinator.askSummaryState {
                case .idle, .loading:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(coordinator.askInputMode == .vlmDirect ? "正在直识原图并提炼要点…" : "正在提炼核心要点…")
                            .font(.popup(name: fontName, size: CGFloat(fontSize)))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                    }
                    .padding(.vertical, 6)

                case let .streaming(partial), let .completed(partial):
                    VStack(alignment: .leading, spacing: 0) {
                        MarkdownResultView(
                            text: partial,
                            font: .popup(name: fontName, size: CGFloat(fontSize))
                        )
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let summaryText = coordinator.askSummaryState.copyableText,
                           !coordinator.askSummaryState.isStreaming
                        {
                            HStack {
                                Spacer()
                                InlineCopyButton(
                                    variant: .borderedMini,
                                    helpText: String(localized: "复制摘要"),
                                    identifier: AskResultViewIdentifier.summaryCopyButton,
                                    toastMessage: String(localized: "已复制摘要"),
                                    onShowCopyToast: onShowCopyToast,
                                    action: { copyRegionText(summaryText) }
                                )
                            }
                            .padding(.top, 4)
                        }
                    }

                case let .error(message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message)
                            .font(.popup(name: fontName, size: CGFloat(fontSize)))
                            .foregroundStyle(LightThemeTokens.errorText)
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Button("重试") {
                                coordinator.startAskSummary(forceRefresh: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button("打开设置") {
                                onOpenSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .lightCardSurface(cornerRadius: 8)
    }

    // MARK: - Smart Mode Chart/Image-Only VLM Confirmation Card

    private var smartVLMConfirmCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "photo.badge.magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                Text("检测到纯图表或无文字截图")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)
            }

            Text("智能模式已为你定位至「询问」槽位。为保护隐私，不会自动上传原图；点击下方按钮后将由视觉模型直识截图内容。")
                .font(.system(size: 11.5))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    coordinator.setAskInputMode(.vlmDirect)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "eye")
                            .font(.system(size: 11, weight: .semibold))
                        Text("VLM 直识原图")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }

                Button {
                    coordinator.selectAction(.pureOCR)
                } label: {
                    Text("查看 OCR")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .background { InteractiveMarker() }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lightCardSurface(cornerRadius: 8)
    }

    // MARK: - Ephemeral Follow-up Turn Card

    private func turnCard(_ turn: TranslationCoordinator.AskTurn) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("Q")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                Text(turn.question)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .textSelection(.enabled)
            }

            Divider()

            switch turn.answer {
            case .idle, .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("思考中…")
                        .font(.popup(name: fontName, size: CGFloat(fontSize)))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }

            case let .streaming(partial), let .completed(partial):
                VStack(alignment: .leading, spacing: 0) {
                    MarkdownResultView(
                        text: partial,
                        font: .popup(name: fontName, size: CGFloat(fontSize))
                    )
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let answerText = turn.answer.copyableText, !turn.answer.isStreaming {
                        HStack {
                            Spacer()
                            InlineCopyButton(
                                variant: .borderedMini,
                                helpText: String(localized: "复制回答"),
                                identifier: AskResultViewIdentifier.turnCopyButton(id: turn.id),
                                toastMessage: String(localized: "已复制回答"),
                                onShowCopyToast: onShowCopyToast,
                                action: { copyRegionText(answerText) }
                            )
                        }
                        .padding(.top, 4)
                    }
                }

            case let .error(message):
                Text(message)
                    .font(.popup(name: fontName, size: CGFloat(fontSize)))
                    .foregroundStyle(LightThemeTokens.errorText)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lightCardSurface(cornerRadius: 8)
    }

    // MARK: - Fixed 36pt Single-Line Follow-Up Input Bar

    private var followUpInputBar: some View {
        HStack(spacing: 6) {
            TextField(
                coordinator.askInputMode == .vlmDirect ? "就这张截图继续追问… (Enter 发送)" : "继续追问（仅本次弹窗有效，关闭即销毁）…",
                text: $followUpText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(LightThemeTokens.textPrimary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
            .onSubmit {
                submitFollowUp()
            }
            .background { InteractiveMarker() }

            if coordinator.isAskStreaming {
                Button {
                    coordinator.stopActionStreaming(for: .ask)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9))
                        Text("停止")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(LightThemeTokens.errorText)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(LightThemeTokens.errorText.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.errorText.opacity(0.25), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .background { InteractiveMarker() }
            } else {
                Button {
                    submitFollowUp()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(
                            followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? LightThemeTokens.textTertiary
                                : LightThemeTokens.pinnedAccent
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(String(localized: "发送追问 (Enter)"))
                .background { InteractiveMarker() }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func copyRegionText(_ text: String) -> Bool {
        if let onCopyText {
            return onCopyText(text)
        }
        return InlineCopyPasteboard.copy(text) != nil
    }

    private func submitFollowUp() {
        guard !coordinator.isAskStreaming else { return }
        let q = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        followUpText = ""
        coordinator.submitAskFollowUp(q)
    }
}
