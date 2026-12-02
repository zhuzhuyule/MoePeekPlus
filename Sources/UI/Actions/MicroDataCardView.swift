import AppKit
import SwiftUI

/// Compact zero-latency light strip at the top of the popup displaying detected local micro-data
/// (Unix timestamps in CST, HEX colors with swatch + RGB, URLs, local file paths) with 1-click copy.
struct MicroDataCardView: View {
    let items: [LocalMicroDataItem]
    let onCopy: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    itemChip(item)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.activePillText)
            }

            Text(item.badgeLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.displayValue)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)

            if case let .url(_, normalized) = item,
               let url = URL(string: normalized),
               LocalMicroDataDetector.isSafeWebURL(url)
            {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "safari")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "在浏览器打开链接"))
                .background { InteractiveMarker() }
            }

            if case let .filePath(_, expanded) = item {
                Button {
                    if let target = LocalMicroDataDetector.safeFinderRevealURL(for: expanded) {
                        NSWorkspace.shared.activateFileViewerSelecting([target])
                    }
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(LightThemeTokens.activePillText)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "在访达中显示"))
                .background { InteractiveMarker() }
            }

            Button {
                ClipboardWriteCoordinator.suppressNextChange(matching: item.copyValue)
                let pb = NSPasteboard.general
                pb.clearContents()
                if item.isSensitiveCopy {
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(item.copyValue, forType: .string)
                    pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                    pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                    pb.writeObjects([pbItem])
                } else {
                    pb.setString(item.copyValue, forType: .string)
                }
                onCopy(item.copyValue)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "复制解析结果"))
            .background { InteractiveMarker() }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
        )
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
        .preferredColorScheme(.light)
    }

    private func barcodeChip(_ item: DetectedBarcodeItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.iconSystemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.badgeLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text(item.safeDisplayText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 210, alignment: .leading)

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
