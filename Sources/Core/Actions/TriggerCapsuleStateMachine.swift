import CoreGraphics
import Foundation

/// Visual and window metrics for the floating trigger capsule (Lead-PM arbitrated + Phase 2.5 dynamic width).
enum TriggerCapsuleMetrics {
    static let shadowPadding: CGFloat = 6
    static let collapsedVisualSize = CGSize(width: 30, height: 30)
    static let collapsedWindowSize = CGSize(
        width: collapsedVisualSize.width + shadowPadding * 2,
        height: collapsedVisualSize.height + shadowPadding * 2
    ) // 42 x 42 pt

    static let expandedHeight: CGFloat = 34
    static let singleActionMinWidth: CGFloat = 76
    static let perActionWidth: CGFloat = 60
    static let capsuleHorizontalChrome: CGFloat = 8
    static let overflowWarningThreshold: Int = 5
    static let smartTrailingDividerExtra: CGFloat = 6
    static let smartMoreButtonWidth: CGFloat = 26

    /// Dynamic visual capsule size based on enabled action count (1 -> 76pt, 4 -> 248pt, 5 -> 308pt, 6 -> 368pt).
    static func expandedVisualSize(forActionCount count: Int) -> CGSize {
        let clamped = max(1, count)
        let width = clamped == 1
            ? singleActionMinWidth
            : CGFloat(clamped) * perActionWidth + capsuleHorizontalChrome
        return CGSize(width: width, height: expandedHeight)
    }

    /// Estimates a compact visual width for the dynamic trailing smart primary action button.
    static func smartPrimaryWidth(for action: SmartTrailingAction) -> CGFloat {
        var textWidth: CGFloat = 0
        for scalar in action.title.unicodeScalars {
            textWidth += scalar.isASCII ? 7.2 : 11.8
        }
        let iconAndPadding: CGFloat = 32
        return min(max(ceil(textWidth + iconAndPadding), 78), 132)
    }

    /// Dynamic visual capsule size combining fixed actions + optional trailing smart slot + "More ▾".
    static func expandedVisualSize(
        forActionCount count: Int,
        smartResolution: SmartTrailingResolution
    ) -> CGSize {
        var base = expandedVisualSize(forActionCount: count)
        guard smartResolution.hasAnySlot else { return base }
        var extra = smartTrailingDividerExtra
        if let primary = smartResolution.primary {
            extra += smartPrimaryWidth(for: primary)
        }
        if !smartResolution.moreItems.isEmpty {
            extra += smartMoreButtonWidth
        }
        base.width += extra
        return base
    }

    /// Dynamic window frame size (visual size + shadow padding on all sides).
    static func expandedWindowSize(forActionCount count: Int) -> CGSize {
        let visual = expandedVisualSize(forActionCount: count)
        return CGSize(
            width: visual.width + shadowPadding * 2,
            height: visual.height + shadowPadding * 2
        )
    }

    static func expandedWindowSize(
        forActionCount count: Int,
        smartResolution: SmartTrailingResolution
    ) -> CGSize {
        let visual = expandedVisualSize(forActionCount: count, smartResolution: smartResolution)
        return CGSize(
            width: visual.width + shadowPadding * 2,
            height: visual.height + shadowPadding * 2
        )
    }

    /// Returns `true` when enabled count exceeds the recommended compact capsule threshold (> 5).
    static func shouldShowOverflowWarning(enabledCount: Int) -> Bool {
        enabledCount > overflowWarningThreshold
    }

    /// Default 4-action visual & window metrics kept for backward compatibility.
    static let expandedVisualSize = expandedVisualSize(forActionCount: 4)
    static let expandedWindowSize = expandedWindowSize(forActionCount: 4)

    static let cursorOffset: CGFloat = 8
    static let screenEdgeMargin: CGFloat = 8

    static let hoverExpandDelay: TimeInterval = 0.18
    static let legacyHoverTriggerDelay: TimeInterval = 0.30
    static let leaveGraceDelay: TimeInterval = 0.35
    static let collapsedAutoDismissDelay: TimeInterval = 3.5
}

/// Pure visual and hit-testing metrics for the Radial Wheel (转盘模式) floating trigger theme.
enum TriggerRadialWheelMetrics {
    static let maxRadialUserActions: Int = CapsuleActionConfig.maxRadialUserActions
    static let centerHubRadius: CGFloat = 24
    static let innerRadius: CGFloat = 28
    static let visualPadding: CGFloat = 12
    /// Shared outer hit-testing margin (`outerRadius + 4pt`) used identically by both
    /// `RadialSectorGeometry.hitTest` and `RadialWheelInteractiveNSView.hitTest(_:)` so hover
    /// and click regions match 1:1 with zero boundary discrepancy.
    static let hitOuterMargin: CGFloat = 4

    /// Content placement for the adaptive-sweep trailing Smart/More sector.
    struct SmartSectorContentLayout: Equatable, Sendable {
        let iconPoint: CGPoint
        let textPoint: CGPoint?
        let maxLabelWidth: CGFloat
        let indicatorDotPoint: CGPoint
    }

    static let smartIndicatorDotDiameter: CGFloat = 4.5
    static let smartIndicatorDotRadius: CGFloat = smartIndicatorDotDiameter / 2.0

    /// Estimates visual display width (in points) for a Smart sector title (`CJK/non-ASCII = 10.0pt`, `ASCII = 6.2pt`).
    static func estimatedTextWidth(forTitle title: String) -> Double {
        title.unicodeScalars.reduce(0.0) { total, scalar in
            total + (scalar.isASCII ? 6.2 : 10.0)
        }
    }

    /// Adaptive angular weight for the trailing Smart sector derived purely from its display title width:
    /// - Short (`<= 24pt`, e.g. `"智能"`): `1.0` (equal split across all sectors)
    /// - Medium (`24..<42pt`, e.g. `"打开链接"`, `"复制颜色"`): smooth `1.18 ... 1.45`
    /// - Long (`>= 42pt`, e.g. `"≈ ¥217.43"`, `"≈ 25.4 cm"`, `"06-01 12:30"`): smooth `1.45 ... 1.85` (capped at `1.85`)
    static func smartSectorWeight(forTitle title: String) -> Double {
        let width = estimatedTextWidth(forTitle: title)
        if width <= 24.0 {
            return 1.0
        } else if width < 42.0 {
            let t = (width - 24.0) / (42.0 - 24.0)
            return 1.18 + t * (1.45 - 1.18)
        } else {
            let t = min(1.0, (width - 42.0) / (70.0 - 42.0))
            return 1.45 + t * (1.85 - 1.45)
        }
    }

    /// Computes exact inscribed icon + upright label + indicator-dot placement and dynamic width for the
    /// trailing Smart/More sector, guaranteeing every corner of both the `14×14pt` icon and `maxLabelWidth×12pt`
    /// label and the `4.5pt` live-detection dot stay inside `[innerRadius, outerRadius]` and angular sector walls
    /// with clean breathing room and zero overlap.
    static func smartSectorContentLayout(
        center: CGPoint,
        sector: RadialSectorGeometry,
        itemCount: Int,
        showLabels: Bool = true,
        innerRadius: CGFloat = innerRadius,
        outerRadius: CGFloat? = nil
    ) -> SmartSectorContentLayout {
        let clampedCount = max(1, itemCount)
        let resolvedOuter = outerRadius ?? Self.outerRadius(forItemCount: clampedCount, showLabels: showLabels)
        let iconHalfW: CGFloat = 7.0
        let iconHalfH: CGFloat = 7.0
        let labelHalfH: CGFloat = 6.0
        let gapWidth: CGFloat = 2.0
        let sweep = sector.sweepDegrees
        let dotRadius = smartIndicatorDotRadius

        func pointToBoxDistance(
            px: CGFloat,
            py: CGFloat,
            bx: CGFloat,
            by: CGFloat,
            halfW: CGFloat,
            halfH: CGFloat
        ) -> CGFloat {
            let dx = max(0, abs(px - bx) - halfW)
            let dy = max(0, abs(py - by) - halfH)
            return hypot(dx, dy)
        }

        func resolveIndicatorDotOffset(
            iconOffset: CGPoint,
            iconBoxHalf: CGFloat,
            textOffset: CGPoint?,
            labelHalfW: CGFloat
        ) -> CGPoint {
            func dotFits(_ candidate: CGPoint) -> Bool {
                let r = hypot(candidate.x, candidate.y)
                if r < innerRadius + dotRadius + 1.0 || r > resolvedOuter - dotRadius - 1.0 {
                    return false
                }
                if sweep < 359.9 {
                    let angleDeg = atan2(Double(candidate.y), Double(candidate.x)) * 180.0 / .pi
                    var diff = (angleDeg - sector.midDegrees).truncatingRemainder(dividingBy: 360.0)
                    if diff > 180.0 { diff -= 360.0 }
                    if diff < -180.0 { diff += 360.0 }
                    let wallMarginDeg = asin(min(0.99, Double((gapWidth / 2.0 + dotRadius + 0.5) / r))) * 180.0 / .pi
                    if abs(diff) >= sweep / 2.0 - wallMarginDeg {
                        return false
                    }
                }
                if pointToBoxDistance(
                    px: candidate.x,
                    py: candidate.y,
                    bx: iconOffset.x,
                    by: iconOffset.y,
                    halfW: iconBoxHalf,
                    halfH: iconBoxHalf
                ) < dotRadius + 1.0 {
                    return false
                }
                if let textOffset, labelHalfW > 0 {
                    if pointToBoxDistance(
                        px: candidate.x,
                        py: candidate.y,
                        bx: textOffset.x,
                        by: textOffset.y,
                        halfW: labelHalfW,
                        halfH: labelHalfH
                    ) < dotRadius + 2.0 {
                        return false
                    }
                }
                return true
            }

            let shoulderX = iconBoxHalf + 3.5
            let candidates: [CGPoint] = [
                CGPoint(x: iconOffset.x + shoulderX, y: iconOffset.y - (iconBoxHalf + 0.5)), // top-right shoulder
                CGPoint(x: iconOffset.x + shoulderX, y: iconOffset.y - iconBoxHalf + 1.5),   // lower right shoulder
                CGPoint(x: iconOffset.x - shoulderX, y: iconOffset.y - (iconBoxHalf + 0.5)), // top-left shoulder
                CGPoint(x: iconOffset.x, y: iconOffset.y - (iconBoxHalf + 3.5)),             // above icon
                CGPoint(x: iconOffset.x + shoulderX + 0.5, y: iconOffset.y),                 // right of icon
                CGPoint(x: iconOffset.x - (shoulderX + 0.5), y: iconOffset.y),               // left of icon
            ]
            for candidate in candidates where dotFits(candidate) {
                return candidate
            }
            return candidates[0]
        }

        guard showLabels else {
            let compactR = iconRadius(forItemCount: clampedCount, showLabels: false)
            let iconOffset = RadialSectorGeometry.labelPoint(
                center: .zero,
                midDegrees: sector.midDegrees,
                radius: compactR
            )
            let dotOffset = resolveIndicatorDotOffset(
                iconOffset: iconOffset,
                iconBoxHalf: 8.0,
                textOffset: nil,
                labelHalfW: 0
            )
            return SmartSectorContentLayout(
                iconPoint: CGPoint(x: center.x + iconOffset.x, y: center.y + iconOffset.y),
                textPoint: nil,
                maxLabelWidth: 0,
                indicatorDotPoint: CGPoint(x: center.x + dotOffset.x, y: center.y + dotOffset.y)
            )
        }

        let verticalHalfOffset: CGFloat = 8.5 // (7 + 6 + 4.0pt gap) / 2
        let rad = sector.midDegrees * .pi / 180.0
        let cosMid = CGFloat(cos(rad))
        let sinMid = CGFloat(sin(rad))

        func boxFits(cx: CGFloat, cy: CGFloat, halfW: CGFloat, halfH: CGFloat) -> Bool {
            // Check exact closest point on the rectangle to the origin for concave inner-ring clearance
            let nearestX = max(cx - halfW, min(0.0, cx + halfW))
            let nearestY = max(cy - halfH, min(0.0, cy + halfH))
            if hypot(nearestX, nearestY) < innerRadius + 1.5 {
                return false
            }

            for sx in [CGFloat(-1), CGFloat(1)] {
                for sy in [CGFloat(-1), CGFloat(1)] {
                    let x = cx + sx * halfW
                    let y = cy + sy * halfH
                    let r = hypot(x, y)
                    if r < innerRadius + 1.5 || r > resolvedOuter - 1.5 {
                        return false
                    }
                    if sweep < 359.9 {
                        let angleDeg = atan2(Double(y), Double(x)) * 180.0 / .pi
                        var diff = (angleDeg - sector.midDegrees).truncatingRemainder(dividingBy: 360.0)
                        if diff > 180.0 { diff -= 360.0 }
                        if diff < -180.0 { diff += 360.0 }
                        let halfGapDeg = asin(min(0.99, Double((gapWidth / 2.0) / r))) * 180.0 / .pi
                        if abs(diff) >= sweep / 2.0 - halfGapDeg {
                            return false
                        }
                    }
                }
            }
            return true
        }

        var bestWidth: CGFloat = 0
        var bestIconOffset = CGPoint.zero
        var bestTextOffset = CGPoint.zero
        let candidateRadii: [CGFloat] = [58, 56, 60, 54, 62, 52, 64]

        for candidateR in candidateRadii {
            let cx = candidateR * cosMid
            let cy = candidateR * sinMid
            let ix = cx
            let iy = cy - verticalHalfOffset
            let tx = cx
            let ty = cy + verticalHalfOffset
            guard boxFits(cx: ix, cy: iy, halfW: iconHalfW, halfH: iconHalfH) else { continue }

            let effectiveSweepRad = min(sweep, 170.0) * .pi / 180.0
            let rawChord = 2.0 * candidateR * CGFloat(sin(effectiveSweepRad / 2.0)) - 10.0
            let minWidth: CGFloat = maxLabelWidth(forItemCount: clampedCount)
            let chordCap = min(84.0, max(minWidth, rawChord))
            guard boxFits(cx: tx, cy: ty, halfW: minWidth / 2.0, halfH: labelHalfH) else { continue }

            var lo = minWidth
            var hi = chordCap
            for _ in 0..<14 {
                let midW = (lo + hi) / 2.0
                if boxFits(cx: tx, cy: ty, halfW: midW / 2.0, halfH: labelHalfH) {
                    lo = midW
                } else {
                    hi = midW
                }
            }

            if lo > bestWidth {
                bestWidth = lo
                bestIconOffset = CGPoint(x: ix, y: iy)
                bestTextOffset = CGPoint(x: tx, y: ty)
            }
        }

        if bestWidth > 0 {
            let quantizedWidth = floor(bestWidth * 2.0) / 2.0
            let dotOffset = resolveIndicatorDotOffset(
                iconOffset: bestIconOffset,
                iconBoxHalf: iconHalfW,
                textOffset: bestTextOffset,
                labelHalfW: quantizedWidth / 2.0
            )
            return SmartSectorContentLayout(
                iconPoint: CGPoint(x: center.x + bestIconOffset.x, y: center.y + bestIconOffset.y),
                textPoint: CGPoint(x: center.x + bestTextOffset.x, y: center.y + bestTextOffset.y),
                maxLabelWidth: quantizedWidth,
                indicatorDotPoint: CGPoint(x: center.x + dotOffset.x, y: center.y + dotOffset.y)
            )
        }

        // Safe fallback to standard radial pairing if an extreme custom radius is passed
        let fallbackIconR = iconRadius(forItemCount: clampedCount, showLabels: true, midDegrees: sector.midDegrees)
        let fallbackTextR = textRadius(forItemCount: clampedCount, midDegrees: sector.midDegrees)
        let fallbackIconOffset = RadialSectorGeometry.labelPoint(center: .zero, midDegrees: sector.midDegrees, radius: fallbackIconR)
        let fallbackTextOffset = RadialSectorGeometry.labelPoint(center: .zero, midDegrees: sector.midDegrees, radius: fallbackTextR)
        let fallbackWidth = maxLabelWidth(forItemCount: clampedCount)
        let fallbackDotOffset = resolveIndicatorDotOffset(
            iconOffset: fallbackIconOffset,
            iconBoxHalf: iconHalfW,
            textOffset: fallbackTextOffset,
            labelHalfW: fallbackWidth / 2.0
        )
        return SmartSectorContentLayout(
            iconPoint: CGPoint(x: center.x + fallbackIconOffset.x, y: center.y + fallbackIconOffset.y),
            textPoint: CGPoint(x: center.x + fallbackTextOffset.x, y: center.y + fallbackTextOffset.y),
            maxLabelWidth: fallbackWidth,
            indicatorDotPoint: CGPoint(x: center.x + fallbackDotOffset.x, y: center.y + fallbackDotOffset.y)
        )
    }

    static func smartSectorLabelWidth(
        for sector: RadialSectorGeometry,
        itemCount: Int,
        innerRadius: CGFloat = innerRadius,
        outerRadius: CGFloat? = nil
    ) -> CGFloat {
        smartSectorContentLayout(
            center: .zero,
            sector: sector,
            itemCount: itemCount,
            showLabels: true,
            innerRadius: innerRadius,
            outerRadius: outerRadius
        ).maxLabelWidth
    }

    /// Adaptive outer ring radius based on total radial item count and dual-ring label visibility.
    /// With `visualPadding = 12` + `shadowPadding = 6`, every side has `18pt` clearance around `outerRadius`
    /// so `1.028×` hover micro-pop and floating glass shadow (`radius: 10, y: 4`) never clip.
    /// - `showLabels == true`:
    ///   - `<= 8`: `92pt` (visual `208×208pt`, window `220×220pt`, angle-aware compact icon + label pairing)
    ///   - `>= 9`: `100pt` (visual `224×224pt`, window `236×236pt`)
    /// - `showLabels == false` (compact icon-only wheel):
    ///   - `<= 8`: `74pt` (visual `172×172pt`, window `184×184pt`)
    ///   - `>= 9`: `82pt` (visual `188×188pt`, window `200×200pt`)
    static func outerRadius(forItemCount count: Int, showLabels: Bool = true) -> CGFloat {
        let clamped = max(1, count)
        if showLabels {
            return clamped <= 8 ? 92 : 100
        } else {
            return clamped <= 8 ? 74 : 82
        }
    }

    /// Closed-form angle-aware `(iconRadius, textRadius)` pairing that keeps a crisp `~4pt`
    /// edge-to-edge gap between the `14×14pt` icon and upright `maxLabelWidth × 12pt` label
    /// across all 360° bearings (eliminating wide top/bottom gaps while preventing horizontal
    /// or diagonal overlap and preserving full inner/outer/angular corner clearance).
    private static func radialPairRadii(
        forItemCount count: Int,
        midDegrees: Double
    ) -> (iconRadius: CGFloat, textRadius: CGFloat) {
        let clamped = max(1, count)
        let isCompactBand = clamped <= 8
        let labelHalfW = maxLabelWidth(forItemCount: clamped) / 2.0
        let sumHalfW: CGFloat = 7.0 + labelHalfW
        let sumHalfH: CGFloat = 7.0 + 6.0
        let targetGap: CGFloat = 4.0

        let rad = midDegrees * .pi / 180.0
        let ux = CGFloat(abs(cos(rad)))
        let uy = CGFloat(abs(sin(rad)))

        let separation: CGFloat
        if ux > 1e-6, (sumHalfW + targetGap) * uy <= sumHalfH * ux {
            separation = (sumHalfW + targetGap) / ux
        } else if uy > 1e-6, (sumHalfH + targetGap) * ux <= sumHalfW * uy {
            separation = (sumHalfH + targetGap) / uy
        } else {
            let b = sumHalfW * ux + sumHalfH * uy
            let c = sumHalfW * sumHalfW + sumHalfH * sumHalfH - targetGap * targetGap
            separation = b + sqrt(max(0, b * b - c))
        }

        let pairMid: CGFloat = isCompactBand
            ? (58.5 - 2.0 * ux)
            : (63.0 - 1.5 * ux)
        return (
            iconRadius: pairMid - separation / 2.0,
            textRadius: pairMid + separation / 2.0
        )
    }

    /// Angle-aware inner ring radius where each sector's icon (or color swatch) is positioned.
    static func iconRadius(forItemCount count: Int, showLabels: Bool = true, midDegrees: Double) -> CGFloat {
        let clamped = max(1, count)
        guard showLabels else {
            return clamped <= 8 ? 51 : 55
        }
        return radialPairRadii(forItemCount: clamped, midDegrees: midDegrees).iconRadius
    }

    /// Backward-compatible icon radius evaluated at the primary `+90°` (6 o'clock) sector bearing.
    static func iconRadius(forItemCount count: Int, showLabels: Bool = true) -> CGFloat {
        iconRadius(forItemCount: count, showLabels: showLabels, midDegrees: 90.0)
    }

    /// Angle-aware outer ring radius where each sector's upright 1-line text label is positioned.
    static func textRadius(forItemCount count: Int, midDegrees: Double) -> CGFloat {
        radialPairRadii(forItemCount: max(1, count), midDegrees: midDegrees).textRadius
    }

    /// Backward-compatible text radius evaluated at the primary `+90°` (6 o'clock) sector bearing.
    static func textRadius(forItemCount count: Int) -> CGFloat {
        textRadius(forItemCount: count, midDegrees: 90.0)
    }

    /// Maximum horizontal width allocated to each upright outer-ring text label.
    static func maxLabelWidth(forItemCount count: Int) -> CGFloat {
        max(1, count) <= 8 ? 34 : 32
    }

    /// Square visual bounding box `(outerRadius * 2 + visualPadding * 2)`.
    static func visualSize(forItemCount count: Int, showLabels: Bool = true) -> CGSize {
        let side = outerRadius(forItemCount: count, showLabels: showLabels) * 2 + visualPadding * 2
        return CGSize(width: side, height: side)
    }

    /// Window frame size (`visualSize + shadowPadding * 2`).
    static func windowSize(forItemCount count: Int, showLabels: Bool = true) -> CGSize {
        let visual = visualSize(forItemCount: count, showLabels: showLabels)
        let pad = TriggerCapsuleMetrics.shadowPadding * 2
        return CGSize(width: visual.width + pad, height: visual.height + pad)
    }
}

/// Polar hit-testing result for the radial wheel.
enum RadialHitResult: Equatable, Sendable {
    case centerHub
    case sector(Int)
    case outside
}

/// Pure, testable polar geometry for radial wheel sectors in SwiftUI top-left Y-down angle space
/// (`0°` = 3 o'clock, `+90°` = 6 o'clock straight bottom, increasing clockwise).
struct RadialSectorGeometry: Equatable, Sendable {
    let index: Int
    let startDegrees: Double
    let endDegrees: Double
    let midDegrees: Double

    var sweepDegrees: Double {
        endDegrees - startDegrees
    }

    /// Partitions a full 360° ring into variable-sweep clockwise sectors proportional to `weights`,
    /// keeping sector `0` strictly centered at `+90°` (6 o'clock straight bottom) and guaranteeing exact 360° closure.
    static func sectors(for weights: [Double]) -> [RadialSectorGeometry] {
        guard !weights.isEmpty else { return [] }
        let safeWeights = weights.map { max(0.01, $0) }
        let totalWeight = safeWeights.reduce(0.0, +)
        let firstSweep = 360.0 * (safeWeights[0] / totalWeight)
        let baseStart = 90.0 - firstSweep / 2.0

        var currentStart = baseStart
        var result: [RadialSectorGeometry] = []
        result.reserveCapacity(safeWeights.count)

        for (idx, weight) in safeWeights.enumerated() {
            let end: Double = if idx == safeWeights.count - 1 {
                baseStart + 360.0
            } else {
                currentStart + 360.0 * (weight / totalWeight)
            }
            let mid = (currentStart + end) / 2.0
            result.append(
                RadialSectorGeometry(
                    index: idx,
                    startDegrees: currentStart,
                    endDegrees: end,
                    midDegrees: mid
                )
            )
            currentStart = end
        }
        return result
    }

    /// Partitions a full 360° ring into `count` symmetric clockwise sectors with item 0 ALWAYS centered at `+90°` (6 o'clock).
    static func sectors(count: Int) -> [RadialSectorGeometry] {
        guard count >= 1 else { return [] }
        let sweep = 360.0 / Double(count)
        let baseStart = 90.0 - sweep / 2.0
        return (0..<count).map { idx in
            let start = baseStart + Double(idx) * sweep
            let end = start + sweep
            let mid = start + sweep / 2.0
            return RadialSectorGeometry(
                index: idx,
                startDegrees: start,
                endDegrees: end,
                midDegrees: mid
            )
        }
    }

    /// Computes the 2D Cartesian center point for a sector's icon/label at `midDegrees` and `radius`.
    static func labelPoint(center: CGPoint, midDegrees: Double, radius: CGFloat) -> CGPoint {
        let radians = midDegrees * .pi / 180.0
        return CGPoint(
            x: center.x + CGFloat(cos(radians)) * radius,
            y: center.y + CGFloat(sin(radians)) * radius
        )
    }

    /// Exact polar hit-test against variable-sweep `[RadialSectorGeometry]` sectors covering the center hub
    /// (`r <= max(innerRadius, centerHubRadius)`), every annular sector (`innerRadius < r <= outerRadius + 4`),
    /// and `.outside` beyond. Normalizes polar angle relative to `sectors[0].startDegrees` into `[0, 360)` with 0° drift.
    static func hitTest(
        point: CGPoint,
        center: CGPoint,
        sectors: [RadialSectorGeometry],
        innerRadius: CGFloat = TriggerRadialWheelMetrics.innerRadius,
        outerRadius: CGFloat,
        centerHubRadius: CGFloat = TriggerRadialWheelMetrics.centerHubRadius
    ) -> RadialHitResult {
        let dx = point.x - center.x
        let dy = point.y - center.y
        let radius = hypot(dx, dy)
        let hubBoundary = max(innerRadius, centerHubRadius)

        if radius <= hubBoundary {
            return .centerHub
        }
        guard !sectors.isEmpty, radius <= outerRadius + TriggerRadialWheelMetrics.hitOuterMargin else {
            return .outside
        }
        if sectors.count == 1 {
            return .sector(sectors[0].index)
        }

        let baseStart = sectors[0].startDegrees
        let angleDegrees = atan2(Double(dy), Double(dx)) * 180.0 / .pi
        var normalized = (angleDegrees - baseStart).truncatingRemainder(dividingBy: 360.0)
        if normalized < 0 {
            normalized += 360.0
        }

        for sector in sectors {
            let relStart = sector.startDegrees - baseStart
            let relEnd = sector.endDegrees - baseStart
            if normalized >= relStart && normalized < relEnd {
                return .sector(sector.index)
            }
        }
        return .sector(sectors[sectors.count - 1].index)
    }

    /// Backward-compatible equal-weight polar hit-test delegating to `hitTest(point:center:sectors:...)`.
    static func hitTest(
        point: CGPoint,
        center: CGPoint,
        itemCount: Int,
        innerRadius: CGFloat = TriggerRadialWheelMetrics.innerRadius,
        outerRadius: CGFloat,
        centerHubRadius: CGFloat = TriggerRadialWheelMetrics.centerHubRadius
    ) -> RadialHitResult {
        hitTest(
            point: point,
            center: center,
            sectors: sectors(count: itemCount),
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            centerHubRadius: centerHubRadius
        )
    }
}

/// Trigger origin for the floating capsule so selection and screenshot modes can carry independent action configs.
enum TriggerCapsuleContext: Equatable, Sendable {
    case selection
    case screenshot

    var actionMode: CapsuleActionMode {
        switch self {
        case .selection: .selection
        case .screenshot: .screenshot
        }
    }
}

/// Concrete action displayed inside the expanded floating capsule.
enum TriggerCapsuleAction: Equatable, Hashable, Identifiable, Sendable {
    case slot(PopupActionSlot)
    case explainWithStyle(SmartPromptStyle)
    case copyAndDismiss
    case searchInBrowser

    var id: String {
        switch self {
        case let .slot(slot): "slot:\(slot.rawValue)"
        case let .explainWithStyle(style): "explainStyle:\(style.rawValue)"
        case .copyAndDismiss: "copyAndDismiss"
        case .searchInBrowser: "searchInBrowser"
        }
    }

    var title: String {
        switch self {
        case let .slot(slot): slot.title
        case let .explainWithStyle(style): style.explainPickerShortTitle
        case .copyAndDismiss: String(localized: "复制")
        case .searchInBrowser: String(localized: "搜索")
        }
    }

    var iconSystemName: String {
        switch self {
        case let .slot(slot): slot.iconSystemName
        case .explainWithStyle(.eli5): "face.smiling"
        case .explainWithStyle(.kiss): "bolt"
        case .explainWithStyle: "lightbulb"
        case .copyAndDismiss: "doc.on.doc"
        case .searchInBrowser: "magnifyingglass"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .slot(.translate): String(localized: "立即翻译")
        case .slot(.explain): String(localized: "详细解释")
        case .slot(.ask): String(localized: "追问 AI")
        case .slot(.pureOCR): String(localized: "提取文字")
        case .explainWithStyle(.kiss): String(localized: "极简核心")
        case .explainWithStyle(.eli5): String(localized: "5岁听懂")
        case .explainWithStyle: String(localized: "智能解释")
        case .copyAndDismiss: String(localized: "复制文本")
        case .searchInBrowser: String(localized: "网页搜索")
        }
    }

    var helpText: String {
        switch self {
        case let .slot(slot): "\(slot.title) (\(slot.shortcutLabel))"
        case let .explainWithStyle(style): style.explainPickerTooltip
        case .copyAndDismiss: String(localized: "复制选中文本并结束")
        case .searchInBrowser: String(localized: "使用默认浏览器搜索并结束")
        }
    }

    static func from(_ kind: CapsuleActionKind) -> TriggerCapsuleAction {
        switch kind {
        case .translate: .slot(.translate)
        case .explain: .slot(.explain)
        case .explainELI5: .explainWithStyle(.eli5)
        case .explainKISS: .explainWithStyle(.kiss)
        case .ask: .slot(.ask)
        case .copy: .copyAndDismiss
        case .search: .searchInBrowser
        case .pureOCR: .slot(.pureOCR)
        }
    }

    static func actions(
        for context: TriggerCapsuleContext,
        config: CapsuleActionConfig = .default,
        theme: TriggerVisualTheme = .capsule
    ) -> [TriggerCapsuleAction] {
        config.enabledKinds(for: context.actionMode, theme: theme).map(from)
    }
}

/// Pure, testable state machine governing the floating trigger ball / dynamic-width capsule.
struct TriggerCapsuleStateMachine: Sendable, Equatable {
    enum State: Equatable, Sendable {
        case hidden
        case collapsed
        case hoveringPreExpand
        case expanded
        case leavingGrace
    }

    enum Event: Equatable, Sendable {
        case show
        case mouseEntered
        case mouseExited
        case hoverDelayFired
        case leaveGraceFired
        case autoDismissFired
        case rightSmartHoldExpand
        case primaryCircleClicked
        case actionClicked(PopupActionSlot)
        case styledExplainClicked(SmartPromptStyle)
        case copyAndDismissClicked
        case searchClicked
        case dismiss
    }

    enum Effect: Equatable, Sendable {
        case startAutoDismissTimer(TimeInterval)
        case cancelAutoDismissTimer
        case startHoverExpandTimer(TimeInterval)
        case cancelHoverExpandTimer
        case startLeaveGraceTimer(TimeInterval)
        case cancelLeaveGraceTimer
        case expandWindow
        case collapseWindow
        case dismissWindow
        case triggerAction(PopupActionSlot)
        case triggerStyledExplain(SmartPromptStyle)
        case copyAndDismiss
        case searchInBrowser
    }

    let mode: TriggerActivationMode
    private(set) var state: State = .hidden

    init(mode: TriggerActivationMode = .clickTranslateHoverExpand) {
        self.mode = mode
    }

    var isExpanded: Bool {
        state == .expanded || state == .leavingGrace
    }

    mutating func send(_ event: Event) -> [Effect] {
        switch event {
        case .show:
            state = .collapsed
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
            ]

        case .dismiss:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .dismissWindow,
            ]

        case .mouseEntered:
            return handleMouseEntered()

        case .mouseExited:
            return handleMouseExited()

        case .hoverDelayFired:
            return handleHoverDelayFired()

        case .leaveGraceFired:
            guard state == .leavingGrace else { return [] }
            state = .collapsed
            return [
                .cancelLeaveGraceTimer,
                .collapseWindow,
                .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
            ]

        case .rightSmartHoldExpand:
            guard state != .hidden else { return [] }
            if state == .expanded {
                return [
                    .cancelHoverExpandTimer,
                    .cancelLeaveGraceTimer,
                    .cancelAutoDismissTimer,
                ]
            }
            state = .expanded
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .expandWindow,
            ]

        case .primaryCircleClicked:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerAction(.translate),
            ]

        case let .actionClicked(slot):
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerAction(slot),
            ]

        case let .styledExplainClicked(style):
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .triggerStyledExplain(style),
            ]

        case .copyAndDismissClicked:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .copyAndDismiss,
            ]

        case .searchClicked:
            guard state != .hidden else { return [] }
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelLeaveGraceTimer,
                .cancelAutoDismissTimer,
                .searchInBrowser,
            ]

        case .autoDismissFired:
            guard state == .collapsed else { return [] }
            state = .hidden
            return [
                .cancelAutoDismissTimer,
                .dismissWindow,
            ]
        }
    }

    private mutating func handleMouseEntered() -> [Effect] {
        switch mode {
        case .clickTranslateHoverExpand:
            switch state {
            case .collapsed:
                state = .hoveringPreExpand
                return [
                    .cancelAutoDismissTimer,
                    .startHoverExpandTimer(TriggerCapsuleMetrics.hoverExpandDelay),
                ]
            case .leavingGrace:
                state = .expanded
                return [.cancelLeaveGraceTimer]
            case .hidden, .hoveringPreExpand, .expanded:
                return []
            }

        case .hover:
            switch state {
            case .collapsed:
                state = .hoveringPreExpand
                return [
                    .cancelAutoDismissTimer,
                    .startHoverExpandTimer(TriggerCapsuleMetrics.legacyHoverTriggerDelay),
                ]
            case .leavingGrace:
                state = .expanded
                return [.cancelLeaveGraceTimer]
            case .hidden, .hoveringPreExpand, .expanded:
                return []
            }

        case .click:
            switch state {
            case .collapsed:
                return [.cancelAutoDismissTimer]
            case .leavingGrace:
                state = .expanded
                return [.cancelLeaveGraceTimer]
            case .hidden, .hoveringPreExpand, .expanded:
                return []
            }
        }
    }

    private mutating func handleMouseExited() -> [Effect] {
        switch mode {
        case .clickTranslateHoverExpand:
            switch state {
            case .hoveringPreExpand:
                state = .collapsed
                return [
                    .cancelHoverExpandTimer,
                    .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
                ]
            case .expanded:
                state = .leavingGrace
                return [.startLeaveGraceTimer(TriggerCapsuleMetrics.leaveGraceDelay)]
            case .hidden, .collapsed, .leavingGrace:
                return []
            }

        case .hover:
            switch state {
            case .hoveringPreExpand:
                state = .collapsed
                return [
                    .cancelHoverExpandTimer,
                    .startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay),
                ]
            case .expanded:
                state = .leavingGrace
                return [.startLeaveGraceTimer(TriggerCapsuleMetrics.leaveGraceDelay)]
            case .hidden, .collapsed, .leavingGrace:
                return []
            }

        case .click:
            switch state {
            case .collapsed:
                return [.startAutoDismissTimer(TriggerCapsuleMetrics.collapsedAutoDismissDelay)]
            case .expanded:
                state = .leavingGrace
                return [.startLeaveGraceTimer(TriggerCapsuleMetrics.leaveGraceDelay)]
            case .hidden, .hoveringPreExpand, .leavingGrace:
                return []
            }
        }
    }

    private mutating func handleHoverDelayFired() -> [Effect] {
        guard state == .hoveringPreExpand else { return [] }
        switch mode {
        case .clickTranslateHoverExpand:
            state = .expanded
            return [
                .cancelHoverExpandTimer,
                .expandWindow,
            ]
        case .hover:
            state = .hidden
            return [
                .cancelHoverExpandTimer,
                .cancelAutoDismissTimer,
                .triggerAction(.translate),
            ]
        case .click:
            return []
        }
    }
}

/// Pure geometry calculator for collapsed ball and dynamically sized expanded capsule frames within `visibleFrame`.
enum TriggerCapsuleGeometry {
    struct ExpandedPlacement: Equatable, Sendable {
        let frame: CGRect
        let flippedLeft: Bool
    }

    /// Computes the collapsed `42×42pt` window frame near `cursorPoint` (offset right & below),
    /// clamping the `30×30pt` visual ball inside `visibleFrame` with `8pt` edge margin.
    static func collapsedFrame(near cursorPoint: CGPoint, visibleFrame: CGRect) -> CGRect {
        let visualSize = TriggerCapsuleMetrics.collapsedVisualSize
        let pad = TriggerCapsuleMetrics.shadowPadding
        let offset = TriggerCapsuleMetrics.cursorOffset
        let margin = TriggerCapsuleMetrics.screenEdgeMargin

        var visualX = cursorPoint.x + offset
        var visualY = cursorPoint.y - offset - visualSize.height

        if visualX + visualSize.width > visibleFrame.maxX - margin {
            visualX = cursorPoint.x - offset - visualSize.width
        }
        if visualY < visibleFrame.minY + margin {
            visualY = cursorPoint.y + offset
        }

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - visualSize.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - visualSize.height)

        visualX = min(max(visualX, minX), maxX)
        visualY = min(max(visualY, minY), maxY)

        return CGRect(
            x: visualX - pad,
            y: visualY - pad,
            width: TriggerCapsuleMetrics.collapsedWindowSize.width,
            height: TriggerCapsuleMetrics.collapsedWindowSize.height
        )
    }

    /// Computes the expanded window frame anchored to `collapsedFrame` for `actionCount` enabled items.
    /// - In `.capsule` mode: flips leftward when overflowing right edge, while preserving vertical centering.
    /// - In `.radialWheel` mode: centers the square visual frame around the collapsed trigger ball center,
    ///   strictly clamped inside `visibleFrame` with `8pt` margin on all 4 edges.
    static func expandedFrame(
        from collapsedFrame: CGRect,
        visibleFrame: CGRect,
        actionCount: Int = 4,
        theme: TriggerVisualTheme = .capsule,
        showRadialLabels: Bool = true
    ) -> ExpandedPlacement {
        let expandedVisual: CGSize = switch theme {
        case .capsule:
            TriggerCapsuleMetrics.expandedVisualSize(forActionCount: actionCount)
        case .radialWheel:
            TriggerRadialWheelMetrics.visualSize(forItemCount: actionCount, showLabels: showRadialLabels)
        }
        return expandedFrame(
            from: collapsedFrame,
            visibleFrame: visibleFrame,
            expandedVisual: expandedVisual,
            theme: theme
        )
    }

    static func expandedFrame(
        from collapsedFrame: CGRect,
        visibleFrame: CGRect,
        expandedVisual: CGSize,
        theme: TriggerVisualTheme = .capsule
    ) -> ExpandedPlacement {
        let pad = TriggerCapsuleMetrics.shadowPadding
        let expandedWindow = CGSize(
            width: expandedVisual.width + pad * 2,
            height: expandedVisual.height + pad * 2
        )
        let margin = TriggerCapsuleMetrics.screenEdgeMargin
        let circleVisual = collapsedFrame.insetBy(dx: pad, dy: pad)

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - expandedVisual.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - expandedVisual.height)

        let visualX: CGFloat
        let visualY: CGFloat
        let flippedLeft: Bool

        switch theme {
        case .capsule:
            let overflowsRight = circleVisual.minX + expandedVisual.width > visibleFrame.maxX - margin
            let rawX = overflowsRight
                ? circleVisual.maxX - expandedVisual.width
                : circleVisual.minX
            let rawY = circleVisual.midY - expandedVisual.height / 2
            visualX = min(max(rawX, minX), maxX)
            visualY = min(max(rawY, minY), maxY)
            flippedLeft = overflowsRight

        case .radialWheel:
            let rawX = circleVisual.midX - expandedVisual.width / 2
            let rawY = circleVisual.midY - expandedVisual.height / 2
            visualX = min(max(rawX, minX), maxX)
            visualY = min(max(rawY, minY), maxY)
            flippedLeft = false
        }

        let windowFrame = CGRect(
            x: visualX - pad,
            y: visualY - pad,
            width: expandedWindow.width,
            height: expandedWindow.height
        )

        return ExpandedPlacement(frame: windowFrame, flippedLeft: flippedLeft)
    }

    /// Computes the borderless floating "More" menu panel frame anchored to the expanded trigger panel.
    /// - In `.capsule` mode: prefers tightly below (or above) the trailing edge; shifts beside if screen is short.
    /// - In `.radialWheel` mode: prefers placing cleanly on the **right** beside the bottom-right `.smartMore` wedge first
    ///   (`gap = 6pt`), then falls back to left -> below -> above so the menu never obscures any wheel sector.
    static func moreMenuFrame(
        anchorPanelFrame: CGRect,
        menuPanelSize: CGSize,
        visibleFrame: CGRect,
        theme: TriggerVisualTheme = .capsule,
        menuShadowPad: CGFloat = 4
    ) -> CGRect {
        let anchorVisualRect = anchorPanelFrame.insetBy(
            dx: TriggerCapsuleMetrics.shadowPadding,
            dy: TriggerCapsuleMetrics.shadowPadding
        )
        let visualWidth = menuPanelSize.width - menuShadowPad * 2
        let visualHeight = menuPanelSize.height - menuShadowPad * 2
        let margin = TriggerCapsuleMetrics.screenEdgeMargin

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - visualWidth)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - visualHeight)

        let visualX: CGFloat
        let visualY: CGFloat

        switch theme {
        case .capsule:
            let gap: CGFloat = 4
            var x = min(max(anchorVisualRect.maxX - visualWidth, minX), maxX)
            let belowY = anchorVisualRect.minY - gap - visualHeight
            let aboveY = anchorVisualRect.maxY + gap
            let fitsBelow = belowY >= minY
            let fitsAbove = aboveY <= maxY

            let y: CGFloat
            if fitsBelow {
                y = belowY
            } else if fitsAbove {
                y = aboveY
            } else {
                y = min(max(anchorVisualRect.maxY - visualHeight, minY), maxY)
                let rightX = anchorVisualRect.maxX + gap
                let leftX = anchorVisualRect.minX - gap - visualWidth
                if rightX <= maxX {
                    x = rightX
                } else if leftX >= minX {
                    x = leftX
                }
            }
            visualX = x
            visualY = y

        case .radialWheel:
            let gap: CGFloat = 6
            let rightX = anchorVisualRect.maxX + gap
            let leftX = anchorVisualRect.minX - gap - visualWidth
            let fitsRight = rightX <= maxX
            let fitsLeft = leftX >= minX

            if fitsRight {
                visualX = rightX
                visualY = min(max(anchorVisualRect.midY - visualHeight / 2, minY), maxY)
            } else if fitsLeft {
                visualX = leftX
                visualY = min(max(anchorVisualRect.midY - visualHeight / 2, minY), maxY)
            } else {
                visualX = min(max(anchorVisualRect.midX - visualWidth / 2, minX), maxX)
                let belowY = anchorVisualRect.minY - gap - visualHeight
                let aboveY = anchorVisualRect.maxY + gap
                if belowY >= minY {
                    visualY = belowY
                } else if aboveY <= maxY {
                    visualY = aboveY
                } else {
                    visualY = min(max(belowY, minY), maxY)
                }
            }
        }

        return CGRect(
            x: visualX - menuShadowPad,
            y: visualY - menuShadowPad,
            width: menuPanelSize.width,
            height: menuPanelSize.height
        )
    }
}
