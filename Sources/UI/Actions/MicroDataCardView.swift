import AppKit
import SwiftUI

/// Compact zero-latency light strip at the top of the popup displaying detected local micro-data
/// (currency with multi-currency references, physical addresses, inline math, URLs, local file paths,
/// timestamps, colors, JWT, Cron, units) with rich 1-click actions.
struct MicroDataCardView: View {
    let items: [LocalMicroDataItem]
    let isSelectionScoped: Bool
    let onCopy: (String) -> Void

    init(
        items: [LocalMicroDataItem],
        isSelectionScoped: Bool = false,
        onCopy: @escaping (String) -> Void
    ) {
        self.items = items
        self.isSelectionScoped = isSelectionScoped
        self.onCopy = onCopy
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if isSelectionScoped {
                    selectionScopeTag
                }
                ForEach(items) { item in
                    itemChip(item)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(LightThemeTokens.subtleSurface)
    }

    private var selectionScopeTag: some View {
        HStack(spacing: 3) {
            Image(systemName: "selection.pin.in.out")
                .font(.system(size: 9.5, weight: .semibold))
            Text(String(localized: "选区"))
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(LightThemeTokens.activePillText)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(LightThemeTokens.activePillBackground, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(LightThemeTokens.activePillBorder, lineWidth: 1)
        )
    }

    private func itemChip(_ item: LocalMicroDataItem) -> some View {
        HStack(spacing: 5) {
            if case let .hexColor(_, _, r, g, b) = item {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0))
                    .frame(width: 12, height: 12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                    )
            } else {
                Image(systemName: item.iconSystemName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
            }

            Text(item.badgeLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.displayValue)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 230, alignment: .leading)

            actionControls(for: item)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func actionControls(for item: LocalMicroDataItem) -> some View {
        switch item {
        case let .url(_, normalized):
            if let url = URL(string: normalized), LocalMicroDataDetector.isSafeWebURL(url) {
                compactIconButton(
                    systemName: "safari",
                    tint: LightThemeTokens.activePillText,
                    help: String(localized: "在浏览器打开链接")
                ) {
                    NSWorkspace.shared.open(url)
                }

                if let cleaned = LocalMicroDataDetector.cleanTrackingURL(url) {
                    compactIconButton(
                        systemName: "sparkles",
                        tint: LightThemeTokens.activePillText,
                        help: String(localized: "去除 \(cleaned.removedCount) 项追踪参数并复制")
                    ) {
                        copyToPasteboard(cleaned.cleaned, toast: String(localized: "已净链复制"))
                    }
                }

                compactIconButton(
                    systemName: "link.badge.plus",
                    tint: LightThemeTokens.textSecondary,
                    help: String(localized: "复制为 Markdown 链接")
                ) {
                    let host = url.host ?? normalized
                    let mdTitle = LocalMicroDataDetector.decodeChineseURL(host) ?? host
                    let mdLink = "[\(mdTitle)](\(url.absoluteString))"
                    copyToPasteboard(mdLink, toast: String(localized: "已复制 Markdown 链接"))
                }
            }

            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制链接")
            ) {
                copyToPasteboard(normalized, toast: String(localized: "已复制链接"))
            }

        case let .filePath(_, expanded):
            compactIconButton(
                systemName: "folder",
                tint: LightThemeTokens.activePillText,
                help: String(localized: "在访达中显示")
            ) {
                if let target = LocalMicroDataDetector.safeFinderRevealURL(for: expanded) {
                    LocalMicroDataDetector.revealInFinderAndActivate(target)
                } else {
                    copyToPasteboard(expanded, toast: String(localized: "路径不存在，已复制路径"))
                }
            }

            compactIconButton(
                systemName: "terminal",
                tint: LightThemeTokens.activePillText,
                help: String(localized: "在终端打开目录")
            ) {
                if let dirURL = LocalMicroDataDetector.safeTerminalDirectoryURL(
                    for: expanded,
                    isPackageCheck: { NSWorkspace.shared.isFilePackage(atPath: $0) }
                ),
                   let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
                {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.open([dirURL], withApplicationAt: terminalURL, configuration: cfg)
                } else {
                    copyToPasteboard(expanded, toast: String(localized: "目录不存在，已复制路径"))
                }
            }

            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制完整路径")
            ) {
                copyToPasteboard(expanded, toast: String(localized: "已复制路径"))
            }

        case let .mathResult(expression, formatted):
            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制计算结果")
            ) {
                copyToPasteboard(formatted, toast: String(localized: "已复制结果 \(formatted)"))
            }

            compactIconButton(
                systemName: "function",
                tint: LightThemeTokens.activePillText,
                help: String(localized: "复制完整等式")
            ) {
                copyToPasteboard("\(expression) = \(formatted)", toast: String(localized: "已复制完整等式"))
            }

        case let .address(_, normalizedAddress):
            if let mapsURL = LocalMicroDataDetector.appleMapsURL(for: normalizedAddress) {
                compactIconButton(
                    systemName: "map",
                    tint: LightThemeTokens.activePillText,
                    help: String(localized: "在 Apple 地图中打开")
                ) {
                    NSWorkspace.shared.open(mapsURL)
                }
            }

            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制地址")
            ) {
                copyToPasteboard(normalizedAddress, toast: String(localized: "已复制地址"))
            }

        case let .currency(_, _, _, convertedDisplay, references):
            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制换算结果 \(convertedDisplay)")
            ) {
                copyToPasteboard(convertedDisplay, toast: String(localized: "已复制 \(convertedDisplay)"))
            }

            ForEach(references) { ref in
                Button {
                    copyToPasteboard(ref.formattedDisplay, toast: String(localized: "已复制 \(ref.formattedDisplay)"))
                } label: {
                    Text(ref.formattedDisplay)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help(String(localized: "点击复制 \(ref.currencyCode) 参考换算"))
                .background { InteractiveMarker() }
            }

        case .unixTimestamp, .hexColor, .unitConversion, .jwtToken, .cronExpression:
            compactIconButton(
                systemName: "doc.on.doc",
                tint: LightThemeTokens.textSecondary,
                help: String(localized: "复制解析结果")
            ) {
                copyToPasteboard(
                    item.copyValue,
                    toast: String(localized: "已复制"),
                    isSensitive: item.isSensitiveCopy
                )
            }
        }
    }

    private func compactIconButton(
        systemName: String,
        tint: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .background { InteractiveMarker() }
    }

    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private func copyToPasteboard(_ value: String, toast: String, isSensitive: Bool = false) {
        ClipboardWriteCoordinator.suppressNextChange(matching: value)
        let pb = NSPasteboard.general
        pb.clearContents()
        if isSensitive {
            let pbItem = NSPasteboardItem()
            pbItem.setString(value, forType: .string)
            pbItem.setData(Data(), forType: Self.concealedType)
            pbItem.setData(Data(), forType: Self.transientType)
            pb.writeObjects([pbItem])
        } else {
            pb.setString(value, forType: .string)
        }
        onCopy(toast)
    }
}

/// Compact light strip surfacing typed QR/barcode scan results from any OCR engine
/// (URL with Open/Clean/Copy, Wi-Fi with one-click password copy, masked TOTP, or plain text).
struct DetectedBarcodeStripView: View {
    let items: [DetectedBarcodeItem]
    let onCopy: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    barcodeChip(item)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(LightThemeTokens.activePillBackground.opacity(0.55))
    }

    private func barcodeChip(_ item: DetectedBarcodeItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.iconSystemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.badgeLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.safeDisplayText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)

            actionButtons(for: item)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LightThemeTokens.activePillBorder.opacity(0.85), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func actionButtons(for item: DetectedBarcodeItem) -> some View {
        switch item {
        case let .url(url, _):
            Button {
                if LocalMicroDataDetector.isSafeWebURL(url) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text(String(localized: "打开"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(LightThemeTokens.activePillBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(String(localized: "在浏览器打开二维码链接"))
            .background { InteractiveMarker() }

            if let cleaned = LocalMicroDataDetector.cleanTrackingURL(url) {
                Button {
                    copyToPasteboard(cleaned.cleaned, toast: String(localized: "已净链复制"))
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(String(localized: "去除 \(cleaned.removedCount) 项追踪参数并复制"))
                .background { InteractiveMarker() }
            }

            copyButton(value: url.absoluteString, toast: String(localized: "已复制链接"), help: String(localized: "复制二维码链接"))

        case let .wifi(ssid, password, _):
            if let password, !password.isEmpty {
                Button {
                    copyToPasteboard(password, toast: String(localized: "已复制 Wi-Fi 密码"), isSensitive: true)
                } label: {
                    Text(String(localized: "复制密码"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LightThemeTokens.activePillBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(String(localized: "复制 Wi-Fi「\(ssid)」密码"))
                .background { InteractiveMarker() }
            } else {
                copyButton(value: ssid, toast: String(localized: "已复制 Wi-Fi 名称"), help: String(localized: "复制 Wi-Fi 名称"))
            }

        case let .totp(_, _, rawURI):
            Button {
                copyToPasteboard(rawURI, toast: String(localized: "已复制 TOTP 配置"), isSensitive: true)
            } label: {
                Text(String(localized: "复制 URI"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.fallbackBannerText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(LightThemeTokens.fallbackBannerBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(String(localized: "敏感凭据已遮罩，点击后复制完整 otpauth URI"))
            .background { InteractiveMarker() }

        case let .text(payload):
            copyButton(value: payload, toast: String(localized: "已复制二维码内容"), help: String(localized: "复制二维码内容"))
        }
    }

    private func copyButton(value: String, toast: String, help: String) -> some View {
        Button {
            copyToPasteboard(value, toast: toast)
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .background { InteractiveMarker() }
    }

    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private func copyToPasteboard(_ value: String, toast: String, isSensitive: Bool = false) {
        ClipboardWriteCoordinator.suppressNextChange(matching: value)
        let pb = NSPasteboard.general
        pb.clearContents()
        if isSensitive {
            let item = NSPasteboardItem()
            item.setString(value, forType: .string)
            item.setData(Data(), forType: Self.concealedType)
            item.setData(Data(), forType: Self.transientType)
            pb.writeObjects([item])
        } else {
            pb.setString(value, forType: .string)
        }
        onCopy(toast)
    }
}
