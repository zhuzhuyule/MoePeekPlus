import AppKit
import Defaults
import SwiftUI

/// Lightweight single-column offline Codec Workbench hosted inside `PopupView`.
/// Adheres strictly to `LightThemeTokens` (light theme, 0 decorative Emoji, SF Symbols + plain text),
/// preview-first copy-on-demand workflow, on-demand masked HMAC secret key with `SelectionMonitorSecureBarrier`,
/// and inline cloud-AI sensitive credential warning.
struct CodecWorkbenchView: View {
    @Binding var inputText: String
    @Binding var selectedMode: CodecWorkbenchMode
    let isAutoDetected: Bool
    let initialFeatureHint: String?
    let isPinned: Bool
    let isCloudAITarget: Bool
    let containerWidth: CGFloat
    let onTogglePin: () -> Void
    let onCopyResult: (CodecTransformOutcome) -> Bool
    let onShowQRCode: (_ payload: String, _ subtitle: String) -> Void
    let onSendToAI: (_ text: String, _ mode: CodecWorkbenchMode, _ redactSensitive: Bool) -> Void
    let onSuppressSelection: () -> Void
    let onExit: () -> Void

    @Default(.popupFontSize) private var fontSize

    @State private var hmacSecretKey: String = ""
    @State private var isSecretVisible: Bool = false
    @State private var didCopyRecently: Bool = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var showSensitiveAIWarning: Bool = false
    @State private var userSelectedModeManually: Bool = false
    @State private var cachedDetectedFeatureHint: String?
    @State private var manualOutcome: CodecTransformOutcome?
    @State private var manualOutcomeInputSnapshot: String = ""
    @State private var manualOutcomeModeSnapshot: CodecWorkbenchMode?
    @State private var manualOutcomeSecretSnapshot: String = ""

    private var hasNonEmptyInput: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isCompactWidth: Bool {
        containerWidth < 405
    }

    private var displayedFeatureHint: String? {
        if !userSelectedModeManually, let initialFeatureHint {
            return initialFeatureHint
        }
        return cachedDetectedFeatureHint
    }

    private func resolvedOutcome(isLargeInput: Bool) -> CodecTransformOutcome? {
        if isLargeInput {
            let currentSecret = selectedMode.requiresSecretKey ? hmacSecretKey : ""
            if let manualOutcome,
               manualOutcomeInputSnapshot == inputText,
               manualOutcomeModeSnapshot == selectedMode,
               manualOutcomeSecretSnapshot == currentSecret
            {
                return manualOutcome
            }
            return nil
        }
        return CodecWorkbenchEngine.transform(
            inputText,
            mode: selectedMode,
            secretKey: selectedMode.requiresSecretKey ? hmacSecretKey : ""
        )
    }

    private func canShowQRCode(for outcome: CodecTransformOutcome?) -> Bool {
        guard let outcome, outcome.hasValidOutput else { return false }
        return outcome.output.utf8.count <= CodecWorkbenchEngine.maxQRCodeUTF8Bytes
    }

    private func qrCodeDisabledReason(for outcome: CodecTransformOutcome?) -> String {
        guard let outcome, outcome.hasValidOutput else {
            return String(localized: "当前无可生成二维码的合法结果")
        }
        if outcome.output.utf8.count > CodecWorkbenchEngine.maxQRCodeUTF8Bytes {
            return String(localized: "结果超过 1,800 字节上限（当前 \(outcome.output.utf8.count) 字节），无法生成二维码")
        }
        return String(localized: "生成二维码")
    }

    private func requiresSensitiveAIWarning(for outcome: CodecTransformOutcome?) -> Bool {
        guard isCloudAITarget else { return false }
        if selectedMode == .jwtDecode || selectedMode.requiresSecretKey {
            return true
        }
        if let outcome, outcome.isSensitive {
            return true
        }
        return SensitiveContentGuard.containsSensitiveSecret(inputText)
    }

    private func runManualTransform() {
        let currentSecret = selectedMode.requiresSecretKey ? hmacSecretKey : ""
        let result = CodecWorkbenchEngine.transform(
            inputText,
            mode: selectedMode,
            secretKey: currentSecret
        )
        manualOutcome = result
        manualOutcomeInputSnapshot = inputText
        manualOutcomeModeSnapshot = selectedMode
        manualOutcomeSecretSnapshot = currentSecret
    }

    private func clearManualOutcome() {
        manualOutcome = nil
        manualOutcomeInputSnapshot = ""
        manualOutcomeModeSnapshot = nil
        manualOutcomeSecretSnapshot = ""
    }

    private func refreshDetectedFeatureHint(for text: String) {
        if CodecWorkbenchEngine.exceedsRealtimeThreshold(text) {
            cachedDetectedFeatureHint = nil
        } else {
            cachedDetectedFeatureHint = CodecWorkbenchEngine.detectMode(for: text).featureHint
        }
    }

    var body: some View {
        let isLargeInput = CodecWorkbenchEngine.exceedsRealtimeThreshold(inputText)
        let currentOutcome = resolvedOutcome(isLargeInput: isLargeInput)

        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.top, isPinned ? LightThemeTokens.pinnedAccentHeight : 0)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                inputSection(isLargeInput: isLargeInput)

                if selectedMode.requiresSecretKey {
                    hmacSecretSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                outputSection(outcome: currentOutcome, isLargeInput: isLargeInput)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if showSensitiveAIWarning {
                sensitiveAIWarningBanner
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            Divider()

            footerActionBar(outcome: currentOutcome)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.16), value: selectedMode.requiresSecretKey)
        .animation(.easeOut(duration: 0.16), value: showSensitiveAIWarning)
        .onAppear {
            if initialFeatureHint == nil {
                refreshDetectedFeatureHint(for: inputText)
            } else {
                cachedDetectedFeatureHint = initialFeatureHint
            }
        }
        .onChange(of: inputText) { _, newValue in
            if !CodecWorkbenchEngine.exceedsRealtimeThreshold(newValue) {
                clearManualOutcome()
            }
            refreshDetectedFeatureHint(for: newValue)
        }
        .onChange(of: selectedMode) { _, newMode in
            if !newMode.requiresSecretKey {
                clearSecretKeyMemory()
            }
            showSensitiveAIWarning = false
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
            clearSecretKeyMemory()
            clearManualOutcome()
            showSensitiveAIWarning = false
        }
    }

    // MARK: - Header (32pt)

    private var headerBar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(CodecWorkbenchMode.Group.allCases, id: \.self) { group in
                    Section(group.displayTitle) {
                        ForEach(CodecWorkbenchMode.modes(in: group)) { mode in
                            Button {
                                onSuppressSelection()
                                userSelectedModeManually = true
                                selectedMode = mode
                            } label: {
                                if mode == selectedMode {
                                    Label(mode.displayTitle, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayTitle)
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right.square")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                    Text(selectedMode.displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .background { InteractiveMarker() }

            if isAutoDetected && !userSelectedModeManually {
                Text(String(localized: "推荐"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 0.75)
                    )
                    .fixedSize()
            }

            if !isCompactWidth {
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(String(localized: "本地计算"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(LightThemeTokens.localBadgeText)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LightThemeTokens.localBadgeBackground, in: Capsule())
                .fixedSize()
            }

            Spacer(minLength: 4)

            Button {
                onSuppressSelection()
                onTogglePin()
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11))
                    .foregroundStyle(isPinned ? LightThemeTokens.pinnedAccent : LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "固定窗口 (⌘P)"))
            .background { InteractiveMarker() }

            Button {
                onSuppressSelection()
                clearSecretKeyMemory()
                onExit()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "关闭工作台 (Esc)"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    // MARK: - Input Section (68pt ~ 140pt)

    private func inputSection(isLargeInput: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(String(localized: "输入"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                if let hint = displayedFeatureHint {
                    Text(hint)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isLargeInput {
                    let mbText = String(format: "%.2f", Double(inputText.utf8.count) / 1_048_576.0)
                    Text(String(localized: "\(mbText) MB · \(inputText.utf8.count) 字节"))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        .fixedSize()
                } else {
                    Text(String(localized: "\(inputText.count) 字 · \(inputText.utf8.count) 字节"))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .fixedSize()
                }
            }

            CodecMonospaceTextView(
                text: $inputText,
                isEditable: true,
                fontSize: CGFloat(max(12, min(fontSize, 13)))
            )
            .padding(6)
            .frame(minHeight: 68, idealHeight: 96, maxHeight: 140)
            .lightCardSurface(cornerRadius: 8)
            .background { InteractiveMarker() }
        }
    }

    // MARK: - Conditional HMAC Secret Key Row (On-Demand + SelectionMonitorSecureBarrier)

    private var hmacSecretSection: some View {
        HStack(spacing: 6) {
            Image(systemName: "key.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textSecondary)

            Text(String(localized: "HMAC 密钥"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .fixedSize()

            CodecSecretKeyField(
                text: $hmacSecretKey,
                isRevealed: isSecretVisible,
                placeholder: String(localized: "仅本地内存计算，关闭即清空")
            )
            .frame(height: 22)

            Button {
                onSuppressSelection()
                isSecretVisible.toggle()
            } label: {
                Image(systemName: isSecretVisible ? "eye.slash" : "eye")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isSecretVisible ? String(localized: "隐藏密钥") : String(localized: "显示明文密钥"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .lightCardSurface(cornerRadius: 6)
        .background { InteractiveMarker() }
    }

    // MARK: - Output Section (Read-Only, Selectable for Recursive Translation)

    private func outputSection(outcome current: CodecTransformOutcome?, isLargeInput: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(String(localized: "结果"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textSecondary)

                Spacer(minLength: 4)

                if let formatLabel = current?.outputFormatLabel {
                    Text(formatLabel)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                }
            }

            if current?.isTruncated == true {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                    Text(String(localized: "内容较长，预览已截断至前 50,000 字符，点击「复制结果」仍可复制完整内容"))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(2)
                }
                .foregroundStyle(LightThemeTokens.fallbackBannerText)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LightThemeTokens.fallbackBannerBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
                )
            }

            Group {
                if isLargeInput, current == nil {
                    VStack(spacing: 8) {
                        Spacer(minLength: 8)
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(LightThemeTokens.fallbackBannerText)
                        let mbText = String(format: "%.2f", Double(inputText.utf8.count) / 1_048_576.0)
                        Text(String(localized: "输入超过 1 MB（当前 \(mbText) MB），已暂停实时转换以保持界面流畅"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.textSecondary)
                            .multilineTextAlignment(.center)
                        Button {
                            onSuppressSelection()
                            runManualTransform()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(String(localized: "手动执行转换"))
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
                        Spacer(minLength: 8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(10)
                    .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                } else if let current, current.isEmptyInput {
                    VStack {
                        Spacer(minLength: 12)
                        Text(String(localized: "粘贴或输入待编解码内容，结果将实时展示"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                            .multilineTextAlignment(.center)
                        Spacer(minLength: 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(8)
                    .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                } else if let errorMessage = current?.errorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(LightThemeTokens.errorText)
                            .padding(.top, 1)
                        Text(errorMessage)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LightThemeTokens.errorText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LightThemeTokens.errorText.opacity(0.45), lineWidth: 1)
                    )
                } else if let current {
                    CodecMonospaceTextView(
                        text: .constant(current.previewOutput),
                        isEditable: false,
                        fontSize: CGFloat(max(12, min(fontSize, 13)))
                    )
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                    )
                    .background { InteractiveMarker() }
                }
            }
            .frame(minHeight: 110, maxHeight: .infinity)
        }
    }

    // MARK: - Inline Sensitive Credential Cloud-AI Warning Banner

    private var sensitiveAIWarningBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(LightThemeTokens.fallbackBannerText)

            Text(String(localized: "检测到疑似密钥/令牌，外发至云端 AI 存在泄露风险。"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LightThemeTokens.fallbackBannerText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                onSuppressSelection()
                let payload = inputText
                let mode = selectedMode
                showSensitiveAIWarning = false
                clearSecretKeyMemory()
                onSendToAI(payload, mode, true)
            } label: {
                Text(String(localized: "脱敏后发送"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(LightThemeTokens.activePillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .background { InteractiveMarker() }

            Button {
                onSuppressSelection()
                showSensitiveAIWarning = false
            } label: {
                Text(String(localized: "取消"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(LightThemeTokens.fallbackBannerBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LightThemeTokens.fallbackBannerBorder, lineWidth: 1)
        )
    }

    // MARK: - Footer Action Bar (38pt)

    private func footerActionBar(outcome current: CodecTransformOutcome?) -> some View {
        let hasValidOutput = current?.hasValidOutput == true
        let qrAllowed = canShowQRCode(for: current)
        return HStack(spacing: 6) {
            secondaryButton(
                icon: "arrow.up.arrow.down",
                title: String(localized: "互换"),
                help: String(localized: "将结果回填至输入并切换反向模式"),
                disabled: !hasValidOutput
            ) {
                guard let current, current.hasValidOutput else { return }
                onSuppressSelection()
                inputText = current.output
                userSelectedModeManually = true
                selectedMode = selectedMode.swappedMode
                showSensitiveAIWarning = false
            }

            secondaryButton(
                icon: "qrcode",
                title: String(localized: "二维码"),
                help: qrCodeDisabledReason(for: current),
                disabled: !qrAllowed
            ) {
                guard let current, current.hasValidOutput else { return }
                onSuppressSelection()
                onShowQRCode(current.output, selectedMode.displayTitle)
            }

            secondaryButton(
                icon: "sparkles",
                title: String(localized: "交给 AI 解码"),
                help: String(localized: "转交 AI 进行语义解读与非标编码分析（HMAC 密钥永不外发）"),
                disabled: !hasNonEmptyInput
            ) {
                onSuppressSelection()
                if requiresSensitiveAIWarning(for: current) {
                    showSensitiveAIWarning = true
                } else {
                    let payload = inputText
                    let mode = selectedMode
                    clearSecretKeyMemory()
                    onSendToAI(payload, mode, false)
                }
            }

            Spacer(minLength: 4)

            Button {
                onSuppressSelection()
                guard let current, current.hasValidOutput else { return }
                if onCopyResult(current) {
                    triggerCopyFeedback()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: didCopyRecently ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(didCopyRecently ? String(localized: "已复制") : String(localized: "复制结果"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(
                    didCopyRecently
                        ? LightThemeTokens.localBadgeText
                        : (hasValidOutput ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            didCopyRecently
                                ? LightThemeTokens.localBadgeBackground
                                : (hasValidOutput ? LightThemeTokens.activePillBackground : LightThemeTokens.subtleSurface)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            didCopyRecently
                                ? LightThemeTokens.localBadgeText.opacity(0.35)
                                : (hasValidOutput ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder),
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(!hasValidOutput)
            .opacity(hasValidOutput ? 1 : 0.6)
            .fixedSize()
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    private func secondaryButton(
        icon: String,
        title: String,
        help: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                if !isCompactWidth {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(disabled ? LightThemeTokens.textTertiary : LightThemeTokens.textSecondary)
            .padding(.horizontal, isCompactWidth ? 7 : 8)
            .padding(.vertical, 4.5)
            .background(
                disabled ? LightThemeTokens.subtleSurface : LightThemeTokens.cardBackground,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .help(help)
        .fixedSize()
        .background { InteractiveMarker() }
    }

    private func triggerCopyFeedback() {
        copyFeedbackTask?.cancel()
        didCopyRecently = true
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            didCopyRecently = false
        }
    }

    private func clearSecretKeyMemory() {
        hmacSecretKey = ""
        isSecretVisible = false
    }
}

// MARK: - Monospace NSTextView Wrapper (Supports Undo/Redo, IME & Read-Only Recursive Selection)

private struct CodecMonospaceTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        ThinOverlayScroller.configure(scrollView, bottomInset: 4)

        let textView = NSTextView()
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.allowsUndo = isEditable
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = LightThemeTokens.textPrimaryNSColor
        textView.insertionPointColor = LightThemeTokens.textPrimaryNSColor
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
            textView.allowsUndo = isEditable
        }
        let targetFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        if textView.font != targetFont {
            textView.font = targetFont
        }
        if !textView.hasMarkedText(), textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            let maxLoc = (text as NSString).length
            let clampedLoc = min(selected.location, maxLoc)
            let clampedLen = min(selected.length, maxLoc - clampedLoc)
            textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodecMonospaceTextView

        init(_ parent: CodecMonospaceTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard parent.isEditable,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText()
            else { return }
            let next = textView.string
            if parent.text != next {
                parent.text = next
            }
        }
    }
}

// MARK: - Secure HMAC Secret Key Field (Blocked from SelectionMonitor Even When Plaintext)

/// Plaintext-toggleable HMAC secret key field that preserves `AXSecureTextField` semantics
/// and blocks `copy:` / `cut:` (`⌘C` / `⌘X`) while allowing typing, paste, select-all, and deletion.
final class CodecSecurePlainTextField: NSTextField {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilitySubrole(.secureTextField)
        cell?.setAccessibilitySubrole(.secureTextField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            currentEditor()?.setAccessibilitySubrole(.secureTextField)
        }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isCopyOrCutKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func copy(_ sender: Any?) {
        // Intentionally blocked for plaintext-revealed HMAC secrets.
    }

    @objc func cut(_ sender: Any?) {
        // Intentionally blocked for plaintext-revealed HMAC secrets.
    }

    static func isCopyOrCutKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased()
        else {
            return false
        }
        return key == "c" || key == "x"
    }
}

/// Container view conforming to `SelectionMonitorSecureBarrier` so `SelectionMonitor` unconditionally
/// refuses to capture text from any descendant field (both masked `NSSecureTextField` and revealed `NSTextField`).
final class CodecSecretKeyContainerView: NSView, SelectionMonitorSecureBarrier {
    let secureField = NSSecureTextField()
    let plainField = CodecSecurePlainTextField()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilitySubrole(.secureTextField)
        configureField(secureField)
        configureField(plainField)
        secureField.setAccessibilitySubrole(.secureTextField)
        secureField.cell?.setAccessibilitySubrole(.secureTextField)
        plainField.setAccessibilitySubrole(.secureTextField)
        plainField.cell?.setAccessibilitySubrole(.secureTextField)
        addSubview(secureField)
        addSubview(plainField)
        plainField.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureField(_ field: NSTextField) {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        field.textColor = LightThemeTokens.textPrimaryNSColor
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.translatesAutoresizingMaskIntoConstraints = false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if CodecSecurePlainTextField.isCopyOrCutKeyEquivalent(event), isEditingSecretField {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private var isEditingSecretField: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === plainField || responder === secureField {
            return true
        }
        if let text = responder as? NSText,
           let delegate = text.delegate as? NSTextField
        {
            return delegate === plainField || delegate === secureField
        }
        return false
    }

    /// Scrubs all in-memory HMAC secret remnants from both text fields, their undo managers,
    /// and any active shared window field editor attached to either field.
    func scrubSecretMemory() {
        if let window,
           let editor = window.firstResponder as? NSTextView,
           let delegate = editor.delegate as? NSTextField,
           delegate === secureField || delegate === plainField
        {
            editor.string = ""
            editor.undoManager?.removeAllActions()
            editor.setAccessibilitySubrole(nil)
            window.endEditing(for: nil)
        }

        if let editor = plainField.currentEditor() {
            editor.string = ""
            editor.undoManager?.removeAllActions()
            editor.setAccessibilitySubrole(nil)
        }
        if let editor = secureField.currentEditor() {
            editor.string = ""
            editor.undoManager?.removeAllActions()
        }

        secureField.stringValue = ""
        plainField.stringValue = ""
        secureField.undoManager?.removeAllActions()
        plainField.undoManager?.removeAllActions()
    }

    override func layout() {
        super.layout()
        secureField.frame = bounds
        plainField.frame = bounds
    }
}

private struct CodecSecretKeyField: NSViewRepresentable {
    @Binding var text: String
    let isRevealed: Bool
    let placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> CodecSecretKeyContainerView {
        let container = CodecSecretKeyContainerView()
        container.secureField.delegate = context.coordinator
        container.plainField.delegate = context.coordinator
        container.secureField.placeholderString = placeholder
        container.plainField.placeholderString = placeholder
        container.secureField.stringValue = text
        container.plainField.stringValue = text
        applyVisibility(container)
        return container
    }

    func updateNSView(_ container: CodecSecretKeyContainerView, context: Context) {
        context.coordinator.parent = self
        if container.secureField.stringValue != text {
            container.secureField.stringValue = text
        }
        if container.plainField.stringValue != text {
            container.plainField.stringValue = text
        }
        if container.secureField.placeholderString != placeholder {
            container.secureField.placeholderString = placeholder
            container.plainField.placeholderString = placeholder
        }
        applyVisibility(container)
    }

    static func dismantleNSView(_ nsView: CodecSecretKeyContainerView, coordinator: Coordinator) {
        nsView.scrubSecretMemory()
        nsView.secureField.delegate = nil
        nsView.plainField.delegate = nil
    }

    private func applyVisibility(_ container: CodecSecretKeyContainerView) {
        let wasPlainHidden = container.plainField.isHidden
        let shouldShowPlain = isRevealed
        container.plainField.isHidden = !shouldShowPlain
        container.secureField.isHidden = shouldShowPlain

        if wasPlainHidden == shouldShowPlain, let window = container.window {
            let activeField = shouldShowPlain ? container.plainField : container.secureField
            let inactiveField = shouldShowPlain ? container.secureField : container.plainField
            if let responder = window.firstResponder as? NSTextView,
               responder.delegate as? NSTextField === inactiveField
            {
                window.makeFirstResponder(activeField)
                if shouldShowPlain {
                    container.plainField.currentEditor()?.setAccessibilitySubrole(.secureTextField)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CodecSecretKeyField

        init(_ parent: CodecSecretKeyField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let field = obj.object as? CodecSecurePlainTextField {
                field.currentEditor()?.setAccessibilitySubrole(.secureTextField)
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if let field = obj.object as? CodecSecurePlainTextField {
                field.currentEditor()?.setAccessibilitySubrole(nil)
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let next = field.stringValue
            if parent.text != next {
                parent.text = next
            }
        }
    }
}
