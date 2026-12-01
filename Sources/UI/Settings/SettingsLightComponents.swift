import SwiftUI

/// Standard light-theme scrollable canvas matching the「快捷交互」tab:
/// `#F8FAFC` subtle surface background, forced `.light` color scheme,
/// 20pt outer padding, and 16pt vertical section rhythm.
struct SettingsLightCanvas<Content: View>: View {
    private let spacing: CGFloat
    private let padding: CGFloat
    private let content: Content

    init(
        spacing: CGFloat = 16,
        padding: CGFloat = 20,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
    }
}

/// Section header aligned with「快捷交互」typography (`13pt semibold` primary title
/// and optional `11pt` secondary caption + trailing action).
struct SettingsLightSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    private let trailing: Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LightThemeTokens.textPrimary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            trailing
        }
    }
}

extension SettingsLightSectionHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

/// Pure white (`#FFFFFF`) continuous rounded card with `1pt #E2E8F0` border.
struct SettingsLightCard<Content: View>: View {
    private let spacing: CGFloat
    private let padding: CGFloat
    private let cornerRadius: CGFloat
    private let content: Content

    init(
        spacing: CGFloat = 10,
        padding: CGFloat = 14,
        cornerRadius: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lightCardSurface(cornerRadius: cornerRadius)
    }
}

/// Convenience section combining a `SettingsLightSectionHeader` and a `SettingsLightCard`.
struct SettingsLightSection<Trailing: View, Content: View>: View {
    let title: String
    var subtitle: String?
    var cardSpacing: CGFloat
    var cardPadding: CGFloat
    private let trailing: Trailing
    private let content: Content

    init(
        _ title: String,
        subtitle: String? = nil,
        cardSpacing: CGFloat = 10,
        cardPadding: CGFloat = 14,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.cardSpacing = cardSpacing
        self.cardPadding = cardPadding
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsLightSectionHeader(title, subtitle: subtitle) {
                trailing
            }
            SettingsLightCard(spacing: cardSpacing, padding: cardPadding) {
                content
            }
        }
    }
}

extension SettingsLightSection where Trailing == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        cardSpacing: CGFloat = 10,
        cardPadding: CGFloat = 14,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.cardSpacing = cardSpacing
        self.cardPadding = cardPadding
        self.trailing = EmptyView()
        self.content = content()
    }
}

/// Subtle 1pt card divider matching `LightThemeTokens.cardBorder`.
struct SettingsLightDivider: View {
    var body: some View {
        Rectangle()
            .fill(LightThemeTokens.cardBorder.opacity(0.75))
            .frame(height: 1)
    }
}
