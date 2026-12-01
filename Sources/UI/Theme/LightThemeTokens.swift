import AppKit
import SwiftUI

/// Immutable sRGB color token with WCAG 2.1 contrast calculation support.
struct LightRGBToken: Sendable, Equatable {
    let hex: String
    let red: Double
    let green: Double
    let blue: Double

    init(hex: String, r: UInt8, g: UInt8, b: UInt8) {
        self.hex = hex
        self.red = Double(r) / 255.0
        self.green = Double(g) / 255.0
        self.blue = Double(b) / 255.0
    }

    func color(opacity: Double = 1.0) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }

    func nsColor(alpha: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: alpha)
    }

    /// Relative luminance per WCAG 2.1 specification.
    var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    /// WCAG 2.1 contrast ratio against another sRGB token (range 1.0...21.0).
    func contrastRatio(against other: LightRGBToken) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }
}

/// Centralized light-theme visual tokens locked for MoePeekPlus (WCAG AA >= 5.10:1).
enum LightThemeTokens: Sendable {
    // MARK: - Glass & Surface Tokens

    static let glassOverlayToken = LightRGBToken(hex: "#F6F8FB", r: 0xF6, g: 0xF8, b: 0xFB)
    static let glassOverlayOpacity: Double = 0.78

    static let cardBackgroundToken = LightRGBToken(hex: "#FFFFFF", r: 0xFF, g: 0xFF, b: 0xFF)
    static let cardBorderToken = LightRGBToken(hex: "#E2E8F0", r: 0xE2, g: 0xE8, b: 0xF0)
    static let cardBorderWidth: CGFloat = 1.0

    static let subtleSurfaceToken = LightRGBToken(hex: "#F8FAFC", r: 0xF8, g: 0xFA, b: 0xFC)

    // MARK: - Text Hierarchy (WCAG AA >= 5.10:1 on #FFFFFF)

    static let textPrimaryToken = LightRGBToken(hex: "#0F172A", r: 0x0F, g: 0x17, b: 0x2A)
    static let textSecondaryToken = LightRGBToken(hex: "#475569", r: 0x47, g: 0x55, b: 0x69)
    static let textTertiaryToken = LightRGBToken(hex: "#5B697C", r: 0x5B, g: 0x69, b: 0x7C)

    // MARK: - Accent, Active Pill & Badges

    static let activePillBackgroundToken = LightRGBToken(hex: "#EFF6FF", r: 0xEF, g: 0xF6, b: 0xFF)
    static let activePillBorderToken = LightRGBToken(hex: "#93C5FD", r: 0x93, g: 0xC5, b: 0xFD)
    static let activePillTextToken = LightRGBToken(hex: "#1D4ED8", r: 0x1D, g: 0x4E, b: 0xD8)

    static let localBadgeBackgroundToken = LightRGBToken(hex: "#ECFDF5", r: 0xEC, g: 0xFD, b: 0xF5)
    static let localBadgeTextToken = LightRGBToken(hex: "#047857", r: 0x04, g: 0x78, b: 0x57)

    static let indraBadgeBackgroundToken = LightRGBToken(hex: "#EEF2FF", r: 0xEE, g: 0xF2, b: 0xFF)
    static let indraBadgeTextToken = LightRGBToken(hex: "#4338CA", r: 0x43, g: 0x38, b: 0xCA)

    static let localCLIBadgeBackgroundToken = LightRGBToken(hex: "#F5F3FF", r: 0xF5, g: 0xF3, b: 0xFF)
    static let localCLIBadgeTextToken = LightRGBToken(hex: "#5B21B6", r: 0x5B, g: 0x21, b: 0xB6)

    static let pinnedAccentToken = LightRGBToken(hex: "#2563EB", r: 0x25, g: 0x63, b: 0xEB)
    static let pinnedAccentHeight: CGFloat = 2.0

    // MARK: - Guidance & Fallback Banners

    static let emptyImageGuideBackgroundToken = LightRGBToken(hex: "#EFF6FF", r: 0xEF, g: 0xF6, b: 0xFF)
    static let emptyImageGuideBorderToken = LightRGBToken(hex: "#BFDBFE", r: 0xBF, g: 0xDB, b: 0xFE)
    static let emptyImageGuideTextToken = LightRGBToken(hex: "#1E40AF", r: 0x1E, g: 0x40, b: 0xAF)

    static let fallbackBannerBackgroundToken = LightRGBToken(hex: "#FFFBEB", r: 0xFF, g: 0xFB, b: 0xEB)
    static let fallbackBannerBorderToken = LightRGBToken(hex: "#FDE68A", r: 0xFD, g: 0xE6, b: 0x8A)
    static let fallbackBannerTextToken = LightRGBToken(hex: "#92400E", r: 0x92, g: 0x40, b: 0x0E)

    // MARK: - Copy Toast Tokens

    static let toastBackgroundToken = LightRGBToken(hex: "#FFFFFF", r: 0xFF, g: 0xFF, b: 0xFF)
    static let toastBackgroundOpacity: Double = 0.94
    static let toastBorderToken = LightRGBToken(hex: "#CBD5E1", r: 0xCB, g: 0xD5, b: 0xE1)
    static let toastBorderWidth: CGFloat = 1.0
    static let toastCheckmarkToken = LightRGBToken(hex: "#047857", r: 0x04, g: 0x78, b: 0x57)
    static let toastTextToken = textPrimaryToken

    static let errorTextToken = LightRGBToken(hex: "#DC2626", r: 0xDC, g: 0x26, b: 0x26)

    // MARK: - SwiftUI Color Convenience Properties

    static var glassOverlay: Color { glassOverlayToken.color(opacity: glassOverlayOpacity) }
    static var cardBackground: Color { cardBackgroundToken.color() }
    static var cardBorder: Color { cardBorderToken.color() }
    static var subtleSurface: Color { subtleSurfaceToken.color() }

    static var textPrimary: Color { textPrimaryToken.color() }
    static var textSecondary: Color { textSecondaryToken.color() }
    static var textTertiary: Color { textTertiaryToken.color() }

    static var activePillBackground: Color { activePillBackgroundToken.color() }
    static var activePillBorder: Color { activePillBorderToken.color() }
    static var activePillText: Color { activePillTextToken.color() }

    static var localBadgeBackground: Color { localBadgeBackgroundToken.color() }
    static var localBadgeText: Color { localBadgeTextToken.color() }

    static var indraBadgeBackground: Color { indraBadgeBackgroundToken.color() }
    static var indraBadgeText: Color { indraBadgeTextToken.color() }

    static var localCLIBadgeBackground: Color { localCLIBadgeBackgroundToken.color() }
    static var localCLIBadgeText: Color { localCLIBadgeTextToken.color() }

    static var pinnedAccent: Color { pinnedAccentToken.color() }

    static var emptyImageGuideBackground: Color { emptyImageGuideBackgroundToken.color() }
    static var emptyImageGuideBorder: Color { emptyImageGuideBorderToken.color() }
    static var emptyImageGuideText: Color { emptyImageGuideTextToken.color() }

    static var fallbackBannerBackground: Color { fallbackBannerBackgroundToken.color() }
    static var fallbackBannerBorder: Color { fallbackBannerBorderToken.color() }
    static var fallbackBannerText: Color { fallbackBannerTextToken.color() }

    static var toastBackground: Color { toastBackgroundToken.color(opacity: toastBackgroundOpacity) }
    static var toastBorder: Color { toastBorderToken.color() }
    static var toastCheckmark: Color { toastCheckmarkToken.color() }
    static var toastText: Color { toastTextToken.color() }

    static var errorText: Color { errorTextToken.color() }

    // MARK: - AppKit Appearance Helpers

    @MainActor
    static var aquaAppearance: NSAppearance? {
        NSAppearance(named: .aqua)
    }

    @MainActor
    static func applyLightAppearance(to window: NSWindow) {
        window.appearance = aquaAppearance
    }

    @MainActor
    static func applyLightAppearance(to popover: NSPopover) {
        popover.appearance = aquaAppearance
    }
}

extension View {
    /// Applies the 3-layer MoePeekPlus light glass backdrop:
    /// `.regularMaterial` + `#F6F8FB` (78%) brightening overlay + `.preferredColorScheme(.light)` + `1pt #E2E8F0` stroke.
    func lightGlassSurface(cornerRadius: CGFloat = 12) -> some View {
        self
            .background {
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    LightThemeTokens.glassOverlay
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(LightThemeTokens.cardBorder, lineWidth: LightThemeTokens.cardBorderWidth)
            )
            .preferredColorScheme(.light)
    }

    /// Applies the solid white card style: `#FFFFFF` background + `1pt #E2E8F0` border.
    func lightCardSurface(cornerRadius: CGFloat = 8) -> some View {
        self
            .background(LightThemeTokens.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(LightThemeTokens.cardBorder, lineWidth: LightThemeTokens.cardBorderWidth)
            )
    }
}
