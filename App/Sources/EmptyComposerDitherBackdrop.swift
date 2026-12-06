import SwiftUI

/// Theme-tinted halftone/dither glow anchored at the bottom of the empty-chat window.
/// On appearance, blooms upward and outward from the bottom center before settling into
/// a gentle, living wave of 4-point sparkle-diamond glyphs behind the composer.
struct EmptyComposerDitherBackdrop: View {
    let composerHeight: CGFloat
    var composerBottomOffset: CGFloat = 0
    var revealID: Int = 0

    @State private var animationStartDate: Date = .now
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var backdropHeight: CGFloat {
        max(composerBottomOffset + composerHeight + 118, 286)
    }

    private var bottomCornerClip: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: AgentLayout.radius,
            bottomTrailingRadius: AgentLayout.radius,
            topTrailingRadius: 0,
            style: .circular
        )
    }

    var body: some View {
        let brand = BrandTheme.shared.color
        let palette = brand.ditherPalette(for: colorScheme)
        let isDark = colorScheme == .dark
        let contrastScale: Double = contrast == .increased ? 0.55 : 1.0

        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let elapsed = reduceMotion ? 10.0 : max(0, timeline.date.timeIntervalSince(animationStartDate))
            let revealRaw = min(elapsed / 0.95, 1.0)
            let reveal = 1.0 - pow(1.0 - revealRaw, 3.0)
            let motionTime = reduceMotion ? 0.0 : elapsed

            ZStack(alignment: .bottom) {
                ambientGlow(
                    palette: palette,
                    isDark: isDark,
                    contrastScale: contrastScale,
                    reveal: reveal,
                    time: motionTime
                )
                ditherMatrix(
                    palette: palette,
                    isDark: isDark,
                    contrastScale: contrastScale,
                    reveal: reveal,
                    time: motionTime
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: backdropHeight)
        .clipShape(bottomCornerClip)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            animationStartDate = .now
        }
        .onChange(of: revealID) { _, _ in
            animationStartDate = .now
        }
    }

    private func ambientGlow(
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        reveal: Double,
        time: Double
    ) -> some View {
        let breath = reduceMotion ? 1.0 : (1.0 + 0.09 * sin(time * 0.85))
        let scale = 0.72 + 0.28 * reveal
        let factor = reveal * breath * contrastScale
        let primaryOpacity = (isDark ? 0.27 : 0.12) * factor
        let highlightOpacity = (isDark ? 0.23 : 0.10) * factor
        let deepOpacity = (isDark ? 0.25 : 0.10) * factor

        let driftX = reduceMotion ? 0.0 : 0.045 * sin(time * 0.55)
        let driftY = reduceMotion ? 0.0 : 0.03 * cos(time * 0.48)

        return ZStack {
            // Left-upper highlight bloom (warm analogous crest)
            RadialGradient(
                stops: [
                    .init(color: palette.highlight.color(opacity: highlightOpacity), location: 0.0),
                    .init(color: palette.highlight.color(opacity: highlightOpacity * 0.45), location: 0.45),
                    .init(color: palette.highlight.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.30 + driftX, y: 0.72 + driftY),
                startRadius: 4,
                endRadius: 260
            )

            // Right-lower companion bloom (deep resonant anchor)
            RadialGradient(
                stops: [
                    .init(color: palette.deep.color(opacity: deepOpacity), location: 0.0),
                    .init(color: palette.deep.color(opacity: deepOpacity * 0.45), location: 0.48),
                    .init(color: palette.deep.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.72 - driftX, y: 0.86 - driftY),
                startRadius: 4,
                endRadius: 270
            )

            // Central brand glow anchored behind the composer
            RadialGradient(
                stops: [
                    .init(color: palette.primary.color(opacity: primaryOpacity), location: 0.0),
                    .init(color: palette.primary.color(opacity: primaryOpacity * 0.50), location: 0.46),
                    .init(color: palette.primary.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.50 + driftX * 0.5, y: 0.82),
                startRadius: 6,
                endRadius: 300
            )
        }
        .scaleEffect(scale, anchor: .bottom)
        // Soft top-edge feather prevents any visible horizontal seam at the frame boundary.
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0), location: 0.00),
                    .init(color: .black.opacity(0.42), location: 0.24),
                    .init(color: .black, location: 0.50),
                    .init(color: .black, location: 1.00),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func ditherMatrix(
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        reveal: Double,
        time: Double
    ) -> some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 1, size.height > 1, reveal > 0.002 else { return }

            // 45°-rotated lattice: horizontal pitch 13 pt, staggered row step 6.5 pt.
            let colStep: CGFloat = 13.0
            let rowStep: CGFloat = 6.5
            let maxRadius: CGFloat = 4.6

            let cols = Int(ceil(size.width / colStep)) + 2
            let rows = Int(ceil(size.height / rowStep)) + 2

            // Center the dome peak around the composer while keeping the bottom area richly filled.
            let composerCenterFromBottom = composerBottomOffset + AgentLayout.composerBottomPadding + composerHeight * 0.48
            let centerYRatio = min(max(1.0 - composerCenterFromBottom / size.height, 0.36), 0.86)
            let front = reveal * 1.42
            let crestDecay = 1.0 - reveal * 0.72

            for row in 0..<rows {
                let py = CGFloat(row) * rowStep
                let ny = Double(py / size.height)
                let topFade = Self.smoothstep(edge0: 0.02, edge1: 0.28, x: ny)
                if topFade <= 0.001 { continue }

                let xOffset: CGFloat = (row & 1) == 1 ? colStep * 0.5 : 0
                let bayerRow = (row & 3) * 4

                for col in 0..<cols {
                    let px = CGFloat(col) * colStep + xOffset - colStep * 0.5
                    if px < -maxRadius || px > size.width + maxRadius { continue }
                    let nx = Double(px / size.width)

                    // Bottom-up radial expansion from bottom center (0.50, 1.04).
                    let ox = (nx - 0.50) * 1.12
                    let oy = (1.04 - ny) * 1.04
                    let originDist = sqrt(ox * ox + oy * oy)
                    let cellReveal = Self.smoothstep(edge0: originDist - 0.24, edge1: originDist + 0.04, x: front)
                    if cellReveal <= 0.002 { continue }

                    // Domed elliptical falloff centered behind the composer; stay rich down to bottom edge.
                    let dx = (nx - 0.50) / 0.66
                    let rawDy = ny - centerYRatio
                    let dy = rawDy < 0 ? (rawDy / max(centerYRatio * 0.96, 0.32)) : (rawDy / 1.55)
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist >= 1.18 { continue }

                    let dome = pow(max(0.0, 1.0 - dist), 1.32)

                    // Continuous organic ripples + subtle per-cell twinkle.
                    let drift1 = sin(nx * 5.4 - ny * 3.6 + time * 1.25)
                    let drift2 = cos(nx * 3.2 + ny * 4.8 - time * 0.92)
                    let ripple = 0.085 * drift1 + 0.065 * drift2
                    let cellPhase = Double((col &* 73 ^ row &* 151) & 255) * (Double.pi * 2.0 / 256.0)
                    let twinkle = 0.055 * sin(time * 2.1 + cellPhase)

                    // Luminous wave crest as the initial bottom-up expansion sweeps across each star.
                    let frontDelta = front - originDist
                    let crest = exp(-(frontDelta * frontDelta) * 26.0) * 0.30 * crestDecay

                    // 4x4 ordered Bayer matrix softens the outer fringe with authentic halftone texture.
                    let bayer = Self.bayer4x4[bayerRow + (col & 3)] - 0.5
                    let fringeFactor = 0.35 + 0.65 * (1.0 - dome)
                    let baseField = (dome + ripple * (0.45 + 0.55 * dome) + twinkle * dome + crest) * topFade
                    let dithered = baseField + bayer * 0.12 * fringeFactor * topFade
                    let strength = min(max(dithered * cellReveal, 0.0), 1.0)
                    if strength < 0.052 { continue }

                    let radius = maxRadius * CGFloat(pow(strength, 0.76))
                    if radius < 0.55 { continue }

                    // Flowing diagonal 3-tone chromatic sweep across the lattice.
                    let colorT = 0.56 * nx + 0.44 * ny + 0.14 * sin(time * 0.62 + nx * 3.0 - ny * 2.1)
                    let alpha: Double
                    if isDark {
                        alpha = (0.14 + 0.74 * pow(strength, 0.86)) * contrastScale
                    } else {
                        alpha = (0.10 + 0.46 * pow(strength, 0.92)) * contrastScale
                    }

                    let path = Self.starPath(centerX: px, centerY: py, radius: radius, strength: strength)
                    context.fill(path, with: .color(palette.color(at: colorT, opacity: alpha)))
                }
            }
        }
    }

    private static func starPath(
        centerX cx: CGFloat,
        centerY cy: CGFloat,
        radius r: CGFloat,
        strength: Double
    ) -> Path {
        var path = Path()
        if r < 1.35 {
            // Crisp diamond for tiny fringe dots.
            path.move(to: CGPoint(x: cx, y: cy - r))
            path.addLine(to: CGPoint(x: cx + r, y: cy))
            path.addLine(to: CGPoint(x: cx, y: cy + r))
            path.addLine(to: CGPoint(x: cx - r, y: cy))
            path.closeSubpath()
            return path
        }

        // Concave 4-pointed sparkle star matching halftone dot-matrix aesthetics.
        let waist = r * CGFloat(0.27 + 0.14 * (1.0 - strength))
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + waist, y: cy - waist))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + waist, y: cy + waist))
        path.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - waist, y: cy + waist))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - waist, y: cy - waist))
        path.closeSubpath()
        return path
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private static let bayer4x4: [Double] = [
         0.0 / 16.0,  8.0 / 16.0,  2.0 / 16.0, 10.0 / 16.0,
        12.0 / 16.0,  4.0 / 16.0, 14.0 / 16.0,  6.0 / 16.0,
         3.0 / 16.0, 11.0 / 16.0,  1.0 / 16.0,  9.0 / 16.0,
        15.0 / 16.0,  7.0 / 16.0, 13.0 / 16.0,  5.0 / 16.0,
    ]
}
