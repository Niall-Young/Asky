import SwiftUI

/// Theme-tinted halftone/dither glow anchored behind the empty-chat composer.
/// Renders an atmospheric ambient wash topped with a 45°-rotated lattice of 4-point
/// sparkle-diamond glyphs whose size and density taper organically upward and outward.
struct EmptyComposerDitherBackdrop: View {
    let composerHeight: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var backdropHeight: CGFloat {
        max(composerHeight + 178, 276)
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

        ZStack(alignment: .bottom) {
            ambientGlow(palette: palette, isDark: isDark, contrastScale: contrastScale)
            ditherMatrix(palette: palette, isDark: isDark, contrastScale: contrastScale)
        }
        .frame(maxWidth: .infinity)
        .frame(height: backdropHeight)
        .clipShape(bottomCornerClip)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ambientGlow(
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double
    ) -> some View {
        let primaryOpacity = (isDark ? 0.26 : 0.12) * contrastScale
        let highlightOpacity = (isDark ? 0.22 : 0.10) * contrastScale
        let deepOpacity = (isDark ? 0.24 : 0.10) * contrastScale

        return ZStack {
            // Left-upper highlight bloom (warm analogous crest)
            RadialGradient(
                stops: [
                    .init(color: palette.highlight.color(opacity: highlightOpacity), location: 0.0),
                    .init(color: palette.highlight.color(opacity: highlightOpacity * 0.45), location: 0.45),
                    .init(color: palette.highlight.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.30, y: 0.80),
                startRadius: 4,
                endRadius: 230
            )

            // Right-lower companion bloom (deep resonant anchor)
            RadialGradient(
                stops: [
                    .init(color: palette.deep.color(opacity: deepOpacity), location: 0.0),
                    .init(color: palette.deep.color(opacity: deepOpacity * 0.45), location: 0.48),
                    .init(color: palette.deep.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.72, y: 0.90),
                startRadius: 4,
                endRadius: 240
            )

            // Central brand glow anchored behind the composer
            RadialGradient(
                stops: [
                    .init(color: palette.primary.color(opacity: primaryOpacity), location: 0.0),
                    .init(color: palette.primary.color(opacity: primaryOpacity * 0.50), location: 0.46),
                    .init(color: palette.primary.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.50, y: 0.88),
                startRadius: 6,
                endRadius: 260
            )
        }
        // Soft top-edge feather prevents any visible horizontal seam at the frame boundary.
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0), location: 0.00),
                    .init(color: .black.opacity(0.45), location: 0.22),
                    .init(color: .black, location: 0.46),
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
        contrastScale: Double
    ) -> some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 1, size.height > 1 else { return }

            // 45°-rotated lattice: horizontal pitch 13 pt, staggered row step 6.5 pt.
            let colStep: CGFloat = 13.0
            let rowStep: CGFloat = 6.5
            let maxRadius: CGFloat = 4.55

            let cols = Int(ceil(size.width / colStep)) + 2
            let rows = Int(ceil(size.height / rowStep)) + 2
            let centerYRatio = max(0.72, 1.0 - (composerHeight * 0.52) / size.height)

            for row in 0..<rows {
                let py = CGFloat(row) * rowStep
                let ny = Double(py / size.height)
                let topFade = Self.smoothstep(edge0: 0.02, edge1: 0.26, x: ny)
                if topFade <= 0.001 { continue }

                let xOffset: CGFloat = (row & 1) == 1 ? colStep * 0.5 : 0
                let bayerRow = (row & 3) * 4

                for col in 0..<cols {
                    let px = CGFloat(col) * colStep + xOffset - colStep * 0.5
                    if px < -maxRadius || px > size.width + maxRadius { continue }
                    let nx = Double(px / size.width)

                    // Domed elliptical falloff centered behind the composer; stay rich toward bottom edge.
                    let dx = (nx - 0.50) / 0.64
                    let rawDy = ny - centerYRatio
                    let dy = rawDy < 0 ? (rawDy / 0.80) : (rawDy / 1.65)
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist >= 1.15 { continue }

                    let dome = pow(max(0.0, 1.0 - dist), 1.38)

                    // Gentle organic asymmetry so the dither arch feels alive rather than rigid.
                    let wave = 0.055 * sin(nx * .pi * 2.2 + 0.55) * cos(ny * .pi * 1.35)

                    // 4x4 ordered Bayer matrix softens the outer fringe with authentic halftone texture.
                    let bayer = Self.bayer4x4[bayerRow + (col & 3)] - 0.5
                    let fringeFactor = 0.35 + 0.65 * (1.0 - dome)
                    let strength = min(max((dome + wave) * topFade + bayer * 0.13 * fringeFactor * topFade, 0.0), 1.0)
                    if strength < 0.055 { continue }

                    let radius = maxRadius * CGFloat(pow(strength, 0.78))
                    if radius < 0.55 { continue }

                    // Diagonal 3-tone chromatic sweep from upper-left highlight through primary to lower-right deep.
                    let colorT = 0.58 * nx + 0.42 * ny + 0.07 * sin(nx * 4.2 - ny * 2.6)
                    let alpha: Double
                    if isDark {
                        alpha = (0.14 + 0.72 * pow(strength, 0.88)) * contrastScale
                    } else {
                        alpha = (0.10 + 0.44 * pow(strength, 0.94)) * contrastScale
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
