import AppKit
import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import Testing
import Textual
@testable import MoePeekPlus

@Suite("Markdown LaTeX Math Offscreen Rendering", .serialized)
struct MarkdownMathRenderingTests {
    /// Kept in sync with Scripts/release-sign.sh mathFonts.bundle pruning allowlist.
    private static let retainedMathFontName = "latinmodern-math"

    @MainActor
    private static func pumpMainRunLoop(for duration: TimeInterval) {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(duration))
    }

    @Test("Default Textual math font matches pruned allowlist and loads cleanly from bundle")
    func defaultMathFontMatchesAllowlistAndLoads() throws {
        let defaultProps = MathProperties()
        #expect(defaultProps.fontName == .latinModern)
        #expect(defaultProps.fontName.rawValue == Self.retainedMathFontName)

        // Locate swiftui-math_SwiftUIMath.bundle inside the host app or loaded bundles.
        let hostResourcesURL = Bundle.main.resourceURL
        let candidateBundleURLs: [URL] = [
            hostResourcesURL?.appendingPathComponent("swiftui-math_SwiftUIMath.bundle/Contents/Resources/mathFonts.bundle"),
            hostResourcesURL?.appendingPathComponent("swiftui-math_SwiftUIMath.bundle/mathFonts.bundle"),
        ].compactMap { $0 }

        let mathFontsBundleURL = candidateBundleURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) })
        let resolvedBundleURL = try #require(
            mathFontsBundleURL,
            "Expected mathFonts.bundle to exist inside MoePeekPlus app bundle resources"
        )
        let mathFontsBundle = try #require(Bundle(url: resolvedBundleURL))

        let otfURL = try #require(
            mathFontsBundle.url(forResource: Self.retainedMathFontName, withExtension: "otf"),
            "Expected \(Self.retainedMathFontName).otf to remain in mathFonts.bundle"
        )
        let plistURL = try #require(
            mathFontsBundle.url(forResource: Self.retainedMathFontName, withExtension: "plist"),
            "Expected \(Self.retainedMathFontName).plist to remain in mathFonts.bundle"
        )

        let otfData = try Data(contentsOf: otfURL)
        #expect(otfData.count > 100_000)
        let provider = try #require(CGDataProvider(data: otfData as CFData))
        let cgFont = try #require(CGFont(provider))
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, 16, nil, nil)
        #expect(CTFontGetUnitsPerEm(ctFont) > 0)

        let plistData = try Data(contentsOf: plistURL)
        #expect(!plistData.isEmpty)
        let plistObject = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        #expect(plistObject is [String: Any])
    }

    @Test("MarkdownResultView renders inline and block LaTeX equations offscreen with non-zero layout")
    @MainActor
    func rendersInlineAndBlockLatexOffscreen() {
        let markdownWithMath = """
        质能方程 $E = mc^2$ 描述了质量与能量的等价关系。

        高斯积分：

        $$\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}$$
        """

        let view = MarkdownResultView(
            text: markdownWithMath,
            font: .system(size: 14)
        )
        .frame(width: 420, alignment: .leading)
        .padding(8)

        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = NSRect(x: 0, y: 0, width: 436, height: 320)

        // Attach to an offscreen window without ordering front (zero focus/GUI interference).
        let offscreenWindow = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 436, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.isReleasedWhenClosed = false
        offscreenWindow.contentView = hostingView

        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        Self.pumpMainRunLoop(for: 0.15)
        hostingView.layoutSubtreeIfNeeded()

        let fittingSize = hostingView.fittingSize
        #expect(fittingSize.width > 0)
        #expect(fittingSize.height > 40)

        // Render offscreen bitmap to verify CoreText/SwiftUIMath drawing executes without crashing.
        let bounds = NSRect(origin: .zero, size: CGSize(width: max(fittingSize.width, 420), height: max(fittingSize.height, 80)))
        hostingView.frame = bounds
        hostingView.layoutSubtreeIfNeeded()
        let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: bounds)
        #expect(bitmap != nil)
        if let bitmap {
            hostingView.cacheDisplay(in: bounds, to: bitmap)
            #expect(bitmap.pixelsWide > 0)
            #expect(bitmap.pixelsHigh > 0)
        }

        offscreenWindow.contentView = nil
        offscreenWindow.close()
    }
}
