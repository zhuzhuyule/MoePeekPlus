import AppKit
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
            // Settings tabs hold a small fixed set of sections; eager VStack avoids
            // macOS 26 LazyLayoutViewCache phase-mutation & AppKit control destroy/rebuild loops.
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LightThemeTokens.subtleSurface)
    }
}

/// Normalized, equality-guarded Slider binding helpers to prevent macOS 26 Solarium
/// `NSSlider` step-alignment write-back oscillations (e.g. non-step persisted values or
/// `Int($0)` truncation).
enum SettingsSliderBinding {
    static func snappedInt(
        _ value: Double,
        in range: ClosedRange<Int>,
        step: Int
    ) -> Int {
        guard value.isFinite else { return range.lowerBound }
        let safeStep = max(1, step)
        let clamped = min(max(value, Double(range.lowerBound)), Double(range.upperBound))
        let offset = clamped - Double(range.lowerBound)
        let steps = (offset / Double(safeStep)).rounded()
        let snapped = range.lowerBound + Int(steps) * safeStep
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    static func intBinding(
        _ source: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int
    ) -> Binding<Double> {
        Binding(
            get: {
                Double(snappedInt(Double(source.wrappedValue), in: range, step: step))
            },
            set: { newValue in
                let currentRaw = source.wrappedValue
                let currentSnapped = snappedInt(Double(currentRaw), in: range, step: step)
                let nextSnapped = snappedInt(newValue, in: range, step: step)
                guard nextSnapped != currentSnapped, nextSnapped != currentRaw else { return }
                source.wrappedValue = nextSnapped
            }
        )
    }

    static func snappedDouble(
        _ value: Double,
        in range: ClosedRange<Double>,
        step: Double
    ) -> Double {
        guard value.isFinite else { return range.lowerBound }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let steps = ((clamped - range.lowerBound) / step).rounded()
        let snapped = range.lowerBound + steps * step
        // Eliminate binary floating-point tail noise (e.g. 0.6000000000000001).
        let rounded = (snapped * 10_000).rounded() / 10_000
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    static func doubleBinding(
        _ source: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double,
        epsilon: Double = 1e-4
    ) -> Binding<Double> {
        Binding(
            get: {
                snappedDouble(source.wrappedValue, in: range, step: step)
            },
            set: { newValue in
                let currentRaw = source.wrappedValue
                let currentSnapped = snappedDouble(currentRaw, in: range, step: step)
                let nextSnapped = snappedDouble(newValue, in: range, step: step)
                guard abs(nextSnapped - currentSnapped) > epsilon,
                      abs(nextSnapped - currentRaw) > epsilon
                else { return }
                source.wrappedValue = nextSnapped
            }
        )
    }
}

/// Hosts a SwiftUI tab view inside a dedicated `NSHostingView` whose AppKit `isHidden`
/// toggles visibility without tearing down the SwiftUI/AppKit hierarchy.
/// Keeping visited tabs hidden via `NSView.isHidden = true` eliminates:
/// - full view/NSTextView/Markdown teardown & rebuild on every tab switch;
/// - hit-testing, cursor-rect, tracking-area, and focus leakage from inactive tabs.
struct KeepAliveVisibilityHost<Content: View>: NSViewRepresentable {
    let isActive: Bool
    let updatesRootView: Bool
    private let makeContent: () -> Content

    init(
        isActive: Bool,
        updatesRootView: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isActive = isActive
        self.updatesRootView = updatesRootView
        self.makeContent = content
    }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let hostingView = NSHostingView(rootView: makeContent())
        hostingView.sizingOptions = []
        hostingView.isHidden = !isActive
        return hostingView
    }

    func updateNSView(_ nsView: NSHostingView<Content>, context: Context) {
        let wasVisible = !nsView.isHidden
        if wasVisible && !isActive {
            // Resign firstResponder when hiding a tab/slot so hidden text fields or field editors
            // never intercept keystrokes or skip focus-loss secret persistence.
            if let window = nsView.window,
               let responderView = window.firstResponder as? NSView,
               responderView === nsView || responderView.isDescendant(of: nsView)
            {
                window.makeFirstResponder(nil)
            }
        }
        if nsView.isHidden == isActive {
            nsView.isHidden = !isActive
        }
        if isActive && updatesRootView {
            nsView.rootView = makeContent()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView _: NSHostingView<Content>,
        context _: Context
    ) -> CGSize? {
        // Defer strictly to parent proposed size so outer layout never queries inner
        // NSHostingView.fittingSize and re-enters ViewGraphRootValueUpdater.
        proposal.replacingUnspecifiedDimensions()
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
