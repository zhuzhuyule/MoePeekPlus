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

/// Centralized adaptive visual tokens for MoePeekPlus (follows macOS Light / Dark appearance
/// automatically while maintaining WCAG AA >= 5.10:1 contrast and crisp dual-stroke HD borders
/// visible over any background color).
enum LightThemeTokens: Sendable {
    // MARK: - Light Palette Tokens (WCAG AA >= 5.10:1)

    static let glassOverlayToken = LightRGBToken(hex: "#F6F8FB", r: 0xF6, g: 0xF8, b: 0xFB)
    static let glassOverlayOpacity: Double = 0.78

    static let cardBackgroundToken = LightRGBToken(hex: "#FFFFFF", r: 0xFF, g: 0xFF, b: 0xFF)
    static let cardBorderToken = LightRGBToken(hex: "#E2E8F0", r: 0xE2, g: 0xE8, b: 0xF0)
    static let cardBorderWidth: CGFloat = 1.0

    static let subtleSurfaceToken = LightRGBToken(hex: "#F8FAFC", r: 0xF8, g: 0xFA, b: 0xFC)

    // MARK: - Dark Palette Tokens (WCAG AA >= 5.10:1)

    static let darkGlassOverlayToken = LightRGBToken(hex: "#161B22", r: 0x16, g: 0x1B, b: 0x22)
    static let darkCardBackgroundToken = LightRGBToken(hex: "#1E242E", r: 0x1E, g: 0x24, b: 0x2E)
    static let darkCardBorderToken = LightRGBToken(hex: "#3A4556", r: 0x3A, g: 0x45, b: 0x56)
    static let darkSubtleSurfaceToken = LightRGBToken(hex: "#151A22", r: 0x15, g: 0x1A, b: 0x22)

    static let darkTextPrimaryToken = LightRGBToken(hex: "#F1F5F9", r: 0xF1, g: 0xF5, b: 0xF9)
    static let darkTextSecondaryToken = LightRGBToken(hex: "#CBD5E1", r: 0xCB, g: 0xD5, b: 0xE1)
    static let darkTextTertiaryToken = LightRGBToken(hex: "#94A3B8", r: 0x94, g: 0xA3, b: 0xB8)

    static let darkActivePillBackgroundToken = LightRGBToken(hex: "#1E3A5F", r: 0x1E, g: 0x3A, b: 0x5F)
    static let darkActivePillBorderToken = LightRGBToken(hex: "#3B82F6", r: 0x3B, g: 0x82, b: 0xF6)
    static let darkActivePillTextToken = LightRGBToken(hex: "#BFDBFE", r: 0xBF, g: 0xDB, b: 0xFE)

    static let darkLocalBadgeBackgroundToken = LightRGBToken(hex: "#064E3B", r: 0x06, g: 0x4E, b: 0x3B)
    static let darkLocalBadgeTextToken = LightRGBToken(hex: "#A7F3D0", r: 0xA7, g: 0xF3, b: 0xD0)

    static let darkIndraBadgeBackgroundToken = LightRGBToken(hex: "#312E81", r: 0x31, g: 0x2E, b: 0x81)
    static let darkIndraBadgeTextToken = LightRGBToken(hex: "#C7D2FE", r: 0xC7, g: 0xD2, b: 0xFE)

    static let darkLocalCLIBadgeBackgroundToken = LightRGBToken(hex: "#3B1F6B", r: 0x3B, g: 0x1F, b: 0x6B)
    static let darkLocalCLIBadgeTextToken = LightRGBToken(hex: "#DDD6FE", r: 0xDD, g: 0xD6, b: 0xFE)

    static let darkPinnedAccentToken = LightRGBToken(hex: "#3B82F6", r: 0x3B, g: 0x82, b: 0xF6)

    static let darkEmptyImageGuideBackgroundToken = LightRGBToken(hex: "#172554", r: 0x17, g: 0x25, b: 0x54)
    static let darkEmptyImageGuideBorderToken = LightRGBToken(hex: "#3B82F6", r: 0x3B, g: 0x82, b: 0xF6)
    static let darkEmptyImageGuideTextToken = LightRGBToken(hex: "#BFDBFE", r: 0xBF, g: 0xDB, b: 0xFE)

    static let darkFallbackBannerBackgroundToken = LightRGBToken(hex: "#451A03", r: 0x45, g: 0x1A, b: 0x03)
    static let darkFallbackBannerBorderToken = LightRGBToken(hex: "#B45309", r: 0xB4, g: 0x53, b: 0x09)
    static let darkFallbackBannerTextToken = LightRGBToken(hex: "#FDE68A", r: 0xFD, g: 0xE6, b: 0x8A)

    static let darkToastBorderToken = LightRGBToken(hex: "#526074", r: 0x52, g: 0x60, b: 0x74)
    static let darkToastCheckmarkToken = LightRGBToken(hex: "#34D399", r: 0x34, g: 0xD3, b: 0x99)
    static let darkErrorTextToken = LightRGBToken(hex: "#F87171", r: 0xF8, g: 0x71, b: 0x71)

    // Flat crisp HD patch border tokens (high contrast over white, black, or vivid color backgrounds)
    static let patchBorderLightToken = LightRGBToken(hex: "#94A3B8", r: 0x94, g: 0xA3, b: 0xB8)
    static let patchBorderDarkToken = LightRGBToken(hex: "#64748B", r: 0x64, g: 0x74, b: 0x8B)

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

    // MARK: - Overlay Scrollbar Knob Tokens

    static let scrollerKnobDefaultToken = LightRGBToken(hex: "#64748B", r: 0x64, g: 0x74, b: 0x8B)
    static let darkScrollerKnobDefaultToken = LightRGBToken(hex: "#94A3B8", r: 0x94, g: 0xA3, b: 0xB8)
    static let scrollerKnobHoverToken = LightRGBToken(hex: "#475569", r: 0x47, g: 0x55, b: 0x69)
    static let darkScrollerKnobHoverToken = LightRGBToken(hex: "#CBD5E1", r: 0xCB, g: 0xD5, b: 0xE1)

    // MARK: - Dynamic System-Adaptive Color Resolution

    private static func dynamicNSColor(
        light: LightRGBToken,
        dark: LightRGBToken,
        lightAlpha: CGFloat = 1.0,
        darkAlpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark.nsColor(alpha: darkAlpha) : light.nsColor(alpha: lightAlpha)
        }
    }

    private static func adaptive(
        light: LightRGBToken,
        dark: LightRGBToken,
        lightAlpha: CGFloat = 1.0,
        darkAlpha: CGFloat = 1.0
    ) -> Color {
        Color(nsColor: dynamicNSColor(light: light, dark: dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }

    static var textPrimaryNSColor: NSColor {
        dynamicNSColor(light: textPrimaryToken, dark: darkTextPrimaryToken)
    }

    static var scrollerKnobDefaultNSColor: NSColor {
        dynamicNSColor(
            light: scrollerKnobDefaultToken,
            dark: darkScrollerKnobDefaultToken,
            lightAlpha: 0.28,
            darkAlpha: 0.28
        )
    }

    static var scrollerKnobHoverNSColor: NSColor {
        dynamicNSColor(
            light: scrollerKnobHoverToken,
            dark: darkScrollerKnobHoverToken,
            lightAlpha: 0.55,
            darkAlpha: 0.55
        )
    }

    // MARK: - SwiftUI Adaptive Color Properties

    static var glassOverlay: Color {
        adaptive(light: glassOverlayToken, dark: darkGlassOverlayToken, lightAlpha: 0.96, darkAlpha: 0.96)
    }
    static var cardBackground: Color { adaptive(light: cardBackgroundToken, dark: darkCardBackgroundToken) }
    static var cardBorder: Color { adaptive(light: cardBorderToken, dark: darkCardBorderToken) }
    static var subtleSurface: Color { adaptive(light: subtleSurfaceToken, dark: darkSubtleSurfaceToken) }

    /// Crisp solid flat patch fill & concentric dual high-definition boundary colors
    /// (outer dark hairline + inner bright catchlight so edges stay sharp over white, black, or vivid backgrounds).
    static var flatPatchFill: Color { adaptive(light: cardBackgroundToken, dark: darkCardBackgroundToken) }
    static var flatPatchBorder: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark
                ? NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.68)
                : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.28)
        })
    }
    static var flatPatchOuterRing: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark
                ? NSColor(srgbRed: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0, alpha: 0.42)
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.90)
        })
    }

    static var textPrimary: Color { adaptive(light: textPrimaryToken, dark: darkTextPrimaryToken) }
    static var textSecondary: Color { adaptive(light: textSecondaryToken, dark: darkTextSecondaryToken) }
    static var textTertiary: Color { adaptive(light: textTertiaryToken, dark: darkTextTertiaryToken) }

    static var activePillBackground: Color { adaptive(light: activePillBackgroundToken, dark: darkActivePillBackgroundToken) }
    static var activePillBorder: Color { adaptive(light: activePillBorderToken, dark: darkActivePillBorderToken) }
    static var activePillText: Color { adaptive(light: activePillTextToken, dark: darkActivePillTextToken) }

    static var localBadgeBackground: Color { adaptive(light: localBadgeBackgroundToken, dark: darkLocalBadgeBackgroundToken) }
    static var localBadgeText: Color { adaptive(light: localBadgeTextToken, dark: darkLocalBadgeTextToken) }

    static var indraBadgeBackground: Color { adaptive(light: indraBadgeBackgroundToken, dark: darkIndraBadgeBackgroundToken) }
    static var indraBadgeText: Color { adaptive(light: indraBadgeTextToken, dark: darkIndraBadgeTextToken) }

    static var localCLIBadgeBackground: Color { adaptive(light: localCLIBadgeBackgroundToken, dark: darkLocalCLIBadgeBackgroundToken) }
    static var localCLIBadgeText: Color { adaptive(light: localCLIBadgeTextToken, dark: darkLocalCLIBadgeTextToken) }

    static var pinnedAccent: Color { adaptive(light: pinnedAccentToken, dark: darkPinnedAccentToken) }

    static var emptyImageGuideBackground: Color { adaptive(light: emptyImageGuideBackgroundToken, dark: darkEmptyImageGuideBackgroundToken) }
    static var emptyImageGuideBorder: Color { adaptive(light: emptyImageGuideBorderToken, dark: darkEmptyImageGuideBorderToken) }
    static var emptyImageGuideText: Color { adaptive(light: emptyImageGuideTextToken, dark: darkEmptyImageGuideTextToken) }

    static var fallbackBannerBackground: Color { adaptive(light: fallbackBannerBackgroundToken, dark: darkFallbackBannerBackgroundToken) }
    static var fallbackBannerBorder: Color { adaptive(light: fallbackBannerBorderToken, dark: darkFallbackBannerBorderToken) }
    static var fallbackBannerText: Color { adaptive(light: fallbackBannerTextToken, dark: darkFallbackBannerTextToken) }

    static var toastBackground: Color {
        adaptive(
            light: toastBackgroundToken,
            dark: darkCardBackgroundToken,
            lightAlpha: CGFloat(toastBackgroundOpacity),
            darkAlpha: 0.96
        )
    }
    static var toastBorder: Color { adaptive(light: toastBorderToken, dark: darkToastBorderToken) }
    static var toastCheckmark: Color { adaptive(light: toastCheckmarkToken, dark: darkToastCheckmarkToken) }
    static var toastText: Color { adaptive(light: textPrimaryToken, dark: darkTextPrimaryToken) }

    static var errorText: Color { adaptive(light: errorTextToken, dark: darkErrorTextToken) }

    static var scrollerKnobDefault: Color { Color(nsColor: scrollerKnobDefaultNSColor) }
    static var scrollerKnobHover: Color { Color(nsColor: scrollerKnobHoverNSColor) }

    // MARK: - AppKit Appearance Helpers

    @MainActor
    static var aquaAppearance: NSAppearance? {
        NSAppearance(named: .aqua)
    }

    /// Inherits macOS system Light / Dark appearance automatically.
    @MainActor
    static func applySystemAppearance(to window: NSWindow) {
        window.appearance = nil
    }

    @MainActor
    static func applySystemAppearance(to popover: NSPopover) {
        popover.appearance = nil
    }

    /// Legacy alias kept for source compatibility — now follows macOS system Light / Dark appearance.
    @MainActor
    static func applyLightAppearance(to window: NSWindow) {
        window.appearance = nil
    }

    @MainActor
    static func applyLightAppearance(to popover: NSPopover) {
        popover.appearance = nil
    }
}

extension View {
    /// Applies the unified flat, high-definition patch surface shared by the main popup panel,
    /// floating capsule, and "More ▾" menu: zero 3D shadow, concentric dual-ring boundary strictly
    /// inside bounds (never clipped by `masksToBounds`), visible over white, black, or vivid backgrounds,
    /// automatically following macOS Light / Dark mode.
    func flatPatchSurface(cornerRadius: CGFloat = 10) -> some View {
        self
            .background(LightThemeTokens.flatPatchFill)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .inset(by: 1)
                    .strokeBorder(LightThemeTokens.flatPatchOuterRing, lineWidth: 0.75)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LightThemeTokens.flatPatchBorder, lineWidth: 1)
            )
    }

    /// Unified main popup surface — crisp flat adaptive patch matching the floating capsule and "More ▾" menu.
    func lightGlassSurface(cornerRadius: CGFloat = 10) -> some View {
        self
            .background(LightThemeTokens.subtleSurface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .inset(by: 1)
                    .strokeBorder(LightThemeTokens.flatPatchOuterRing, lineWidth: 0.75)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LightThemeTokens.flatPatchBorder, lineWidth: 1)
            )
    }

    /// Applies the solid adaptive card style: `cardBackground` + `1pt cardBorder`.
    func lightCardSurface(cornerRadius: CGFloat = 8) -> some View {
        self
            .background(LightThemeTokens.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: LightThemeTokens.cardBorderWidth)
            )
    }
}
