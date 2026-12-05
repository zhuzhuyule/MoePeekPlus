import AppKit
import SwiftUI

/// Reusable light-themed draggable app token that exports the current `.app` bundle as a `fileURL`
/// for drag-and-drop authorization into System Settings → Privacy & Security lists.
struct DraggableAppTokenView: View {
    var bundleURL: URL = Bundle.main.bundleURL
    var compact: Bool = false
    var showHint: Bool = true

    @State private var isHovering = false

    private var appDisplayName: String {
        let name = bundleURL.deletingPathExtension().lastPathComponent
        return name.isEmpty ? "MoePeekPlus" : name
    }

    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            tokenChip
                .onDrag {
                    PermissionDragItemFactory.makeAppBundleItemProvider(bundleURL: bundleURL)
                } preview: {
                    dragPreview
                }
                .onHover { hovering in
                    isHovering = hovering
                }

            if showHint {
                Text("Drag the app icon into the opened System Settings list (or click + to select manually)")
                    .font(compact ? .caption2 : .caption)
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tokenChip: some View {
        HStack(spacing: compact ? 6 : 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: compact ? 22 : 28, height: compact ? 22 : 28)

            Text(appDisplayName)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)
                .lineLimit(1)

            Image(systemName: "hand.draw")
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(isHovering ? LightThemeTokens.activePillText : LightThemeTokens.textTertiary)
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 5 : 7)
        .background(
            RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                .fill(isHovering ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                .strokeBorder(
                    isHovering ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 2.5])
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous))
        .help(String(localized: "Drag the app icon into the opened System Settings list (or click + to select manually)"))
    }

    private var dragPreview: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 28, height: 28)
            Text(appDisplayName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
