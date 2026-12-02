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
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.copyValue, forType: .string)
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
