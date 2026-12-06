import SwiftUI

/// Theme-tinted halftone/dither glow centered behind the empty-chat hero composer.
/// On appearance, blooms radially outward from the center, sweeps a flowing luminous wave
/// across the dot lattice from left to right, and dissolves the dots into a pure ambient glow gradient.
struct EmptyComposerDitherBackdrop: View {
    let composerHeight: CGFloat
    var composerBottomOffset: CGFloat = 0
    var revealID: Int = 0

    @State private var animationStartDate: Date = .now
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let brand = BrandTheme.shared.color
        let palette = brand.ditherPalette(for: colorScheme)
        let isDark = colorScheme == .dark
        let contrastScale: Double = contrast == .increased ? 0.55 : 1.0

        GeometryReader { proxy in
            let size = proxy.size
            let composerCenterFromBottom = composerBottomOffset + AgentLayout.composerBottomPadding + composerHeight * 0.5
            let centerYRatio = size.height > 1
                ? min(max(1.0 - Double(composerCenterFromBottom / size.height), 0.25), 0.78)
                : 0.50

            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
                let elapsed = reduceMotion ? 10.0 : max(0, timeline.date.timeIntervalSince(animationStartDate))
                let revealRaw = min(elapsed / 1.15, 1.0)
                let reveal = Self.smoothstep(edge0: 0.0, edge1: 1.0, x: revealRaw)
                let sweepRaw = reduceMotion ? 1.0 : min(max((elapsed - 1.05) / 1.90, 0.0), 1.0)
                let sweepProgress = Self.smoothstep(edge0: 0.0, edge1: 1.0, x: sweepRaw)
                let pureGlowMix = Self.smoothstep(edge0: 0.15, edge1: 1.0, x: sweepProgress)
                let motionTime = reduceMotion ? 0.0 : elapsed

                ZStack {
                    ambientGlow(
                        palette: palette,
                        isDark: isDark,
                        contrastScale: contrastScale,
                        centerYRatio: centerYRatio,
                        reveal: reveal,
                        pureGlowMix: pureGlowMix,
                        time: motionTime
                    )
                    if !reduceMotion && sweepProgress < 0.999 {
                        ditherMatrix(
                            palette: palette,
                            isDark: isDark,
                            contrastScale: contrastScale,
                            centerYRatio: centerYRatio,
                            reveal: reveal,
                            sweepProgress: sweepProgress,
                            time: motionTime
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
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
        centerYRatio: Double,
        reveal: Double,
        pureGlowMix: Double,
        time: Double
    ) -> some View {
        let breath = reduceMotion ? 1.0 : (1.0 + 0.14 * sin(time * 0.52))
        let leftPulse = reduceMotion ? 1.0 : (0.82 + 0.30 * (0.5 + 0.5 * sin(time * 0.44)))
        let rightPulse = reduceMotion ? 1.0 : (0.82 + 0.30 * (0.5 + 0.5 * cos(time * 0.40)))
        let scale = 0.72 + 0.28 * reveal
        // Gently enrich the ambient glow as the dither lattice dissolves into pure gradient light.
        let glowEnrich = 1.0 + 0.38 * pureGlowMix
        let factor = reveal * breath * glowEnrich * contrastScale
        let primaryOpacity = (isDark ? 0.30 : 0.14) * factor
        let highlightOpacity = (isDark ? 0.28 : 0.13) * factor * leftPulse
        let deepOpacity = (isDark ? 0.28 : 0.12) * factor * rightPulse

        let driftX = reduceMotion ? 0.0 : 0.16 * sin(time * 0.36)
        let driftY = reduceMotion ? 0.0 : 0.05 * cos(time * 0.29)

        return ZStack {
            // Left-upper highlight bloom (warm analogous crest)
            RadialGradient(
                stops: [
                    .init(color: palette.highlight.color(opacity: highlightOpacity), location: 0.0),
                    .init(color: palette.highlight.color(opacity: highlightOpacity * 0.45), location: 0.45),
                    .init(color: palette.highlight.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.34 + driftX, y: centerYRatio - 0.05 + driftY),
                startRadius: 4,
                endRadius: 240
            )

            // Right-lower companion bloom (deep resonant anchor)
            RadialGradient(
                stops: [
                    .init(color: palette.deep.color(opacity: deepOpacity), location: 0.0),
                    .init(color: palette.deep.color(opacity: deepOpacity * 0.45), location: 0.48),
                    .init(color: palette.deep.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.66 - driftX, y: centerYRatio + 0.05 - driftY),
                startRadius: 4,
                endRadius: 250
            )

            // Central brand glow anchored right behind the centered composer
            RadialGradient(
                stops: [
                    .init(color: palette.primary.color(opacity: primaryOpacity), location: 0.0),
                    .init(color: palette.primary.color(opacity: primaryOpacity * 0.50), location: 0.46),
                    .init(color: palette.primary.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: 0.50 + driftX * 0.5, y: centerYRatio),
                startRadius: 6,
                endRadius: 270
            )
        }
        .scaleEffect(scale, anchor: UnitPoint(x: 0.5, y: centerYRatio))
    }

    private func ditherMatrix(
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        centerYRatio: Double,
        reveal: Double,
        sweepProgress: Double,
        time: Double
    ) -> some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 1, size.height > 1, reveal > 0.002, sweepProgress < 0.999 else { return }

            // 45°-rotated lattice: horizontal pitch 13 pt, staggered row step 6.5 pt.
            let colStep: CGFloat = 13.0
            let rowStep: CGFloat = 6.5
            let maxRadius: CGFloat = 4.6

            let cols = Int(ceil(size.width / colStep)) + 2
            let rows = Int(ceil(size.height / rowStep)) + 2

            let aspectY = Double(size.height / size.width)
            let front = reveal * 0.92
            let crestDecay = 1.0 - reveal * 0.78

            // Left-to-right luminous sweep that activates after reveal, flows across the dots, and dissolves them.
            let sweepX = -0.32 + sweepProgress * 1.72
            let sweepActive = sweepProgress > 0.001 && sweepProgress < 0.999

            for row in 0..<rows {
                let py = CGFloat(row) * rowStep
                let ny = Double(py / size.height)
                let dy = (ny - centerYRatio) / 0.34
                if abs(dy) >= 1.16 { continue }

                let xOffset: CGFloat = (row & 1) == 1 ? colStep * 0.5 : 0
                let bayerRow = (row & 3) * 4

                for col in 0..<cols {
                    let px = CGFloat(col) * colStep + xOffset - colStep * 0.5
                    if px < -maxRadius || px > size.width + maxRadius { continue }
                    let nx = Double(px / size.width)

                    // Behind the left-to-right sweep, dots smoothly dissolve into the pure ambient glow.
                    let dissolveMask = Self.smoothstep(edge0: sweepX - 0.34, edge1: sweepX - 0.02, x: nx)
                    if dissolveMask <= 0.002 { continue }

                    // Symmetrical elliptical halo centered behind the composer.
                    let dx = (nx - 0.50) / 0.56
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist >= 1.15 { continue }

                    // Radial expansion outward from the center behind the composer.
                    let ox = (nx - 0.50) * 1.15
                    let oy = (ny - centerYRatio) * aspectY * 1.15
                    let originDist = sqrt(ox * ox + oy * oy)
                    let cellReveal = Self.smoothstep(edge0: originDist - 0.24, edge1: originDist + 0.05, x: front)
                    if cellReveal <= 0.002 { continue }

                    let dome = pow(max(0.0, 1.0 - dist), 1.38)

                    // Flowing left-to-right wave crest: lights up and gently glides each dot rightward as it passes.
                    let dxSweep = (nx - sweepX) + (ny - centerYRatio) * 0.14
                    let waveCrest = sweepActive ? exp(-(dxSweep * dxSweep) * 26.0) : 0.0

                    // Gentle ambient shimmer while dots are visible.
                    let cellPhase = Double((col &* 73 ^ row &* 151) & 255) * (Double.pi * 2.0 / 256.0)
                    let twinkle = 0.06 * sin(time * 1.5 + cellPhase)

                    // Soft luminous wave crest as the initial radial bloom unfurls outward from center.
                    let frontDelta = front - originDist
                    let revealCrest = exp(-(frontDelta * frontDelta) * 22.0) * 0.24 * crestDecay

                    // 4x4 ordered Bayer matrix softens the outer fringe with authentic halftone texture.
                    let bayer = Self.bayer4x4[bayerRow + (col & 3)] - 0.5
                    let fringeFactor = 0.35 + 0.65 * (1.0 - dome)
                    let baseField = dome + twinkle * dome + revealCrest + waveCrest * 0.42 * (0.4 + 0.6 * dome)
                    let dithered = baseField + bayer * 0.12 * fringeFactor
                    let strength = min(max(dithered * cellReveal * dissolveMask, 0.0), 1.0)
                    if strength < 0.048 { continue }

                    let radius = maxRadius * CGFloat(pow(strength, 0.74))
                    if radius < 0.55 { continue }

                    // Physically glide dots subtly rightward & upward as the luminous wave sweeps across.
                    let drawX = px + CGFloat(waveCrest * 6.0)
                    let drawY = py - CGFloat(waveCrest * 3.0)

                    // Sweep crest illuminates dots toward the bright highlight hue.
                    let spatialGrad = 0.52 * nx + 0.42 * (ny - centerYRatio + 0.5)
                    let colorT = max(0.0, spatialGrad - waveCrest * 0.55)
                    let luminousBoost = 1.0 + waveCrest * 0.38
                    let alpha: Double
                    if isDark {
                        alpha = min((0.14 + 0.76 * pow(strength, 0.84)) * luminousBoost, 0.96) * contrastScale
                    } else {
                        alpha = min((0.10 + 0.48 * pow(strength, 0.90)) * luminousBoost, 0.68) * contrastScale
                    }

                    let path = Self.starPath(centerX: drawX, centerY: drawY, radius: radius, strength: strength)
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
