import SwiftUI

/// A reusable card showing permission status with an action button and optional draggable app token.
struct PermissionCardView: View {
    let icon: String
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let isGranted: Bool
    var showDragToken: Bool = false
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(LightThemeTokens.textPrimary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(LightThemeTokens.textSecondary)
                }

                Spacer()

                if isGranted {
                    Text("Granted")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.green.opacity(0.1), in: Capsule())
                } else {
                    Button("Open Settings") {
                        onOpenSettings()
                    }
                    .controlSize(.small)
                }
            }

            if !isGranted, showDragToken {
                DraggableAppTokenView(compact: true)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(12)
        .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
        )
    }
}
