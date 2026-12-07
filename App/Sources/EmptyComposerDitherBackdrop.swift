import SwiftUI

/// Theme-tinted halftone/dither glow centered behind the empty-chat hero composer.
/// On appearance, blooms organically outward from the center, sweeps an undulating luminous wave
/// across the delicate dot lattice from left to right, and melts the dots into a living,
/// continuously flowing multi-lobe diffused aurora glow.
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
                // Snappy cubic-out bloom synchronized with the greeting typewriter (~0.82s).
                let revealRaw = min(elapsed / 0.82, 1.0)
                let reveal = 1.0 - pow(1.0 - revealRaw, 3.0)
                // Crisp, decisive left-to-right luminous sweep that clears the dots cleanly (~0.92s).
                let sweepRaw = reduceMotion ? 1.0 : min(max((elapsed - 0.80) / 0.92, 0.0), 1.0)
                let sweepProgress = Self.crispSweep(sweepRaw)
                let pureGlowMix = Self.smoothstep(edge0: 0.08, edge1: 0.82, x: sweepProgress)
                let sweepSurge = sin(sweepProgress * Double.pi)
                let motionTime = reduceMotion ? 0.0 : elapsed

                ZStack {
                    ambientGlow(
                        size: size,
                        palette: palette,
                        isDark: isDark,
                        contrastScale: contrastScale,
                        centerYRatio: centerYRatio,
                        reveal: reveal,
                        pureGlowMix: pureGlowMix,
                        sweepProgress: sweepProgress,
                        sweepSurge: sweepSurge,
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
        size: CGSize,
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        centerYRatio: Double,
        reveal: Double,
        pureGlowMix: Double,
        sweepProgress: Double,
        sweepSurge: Double,
        time: Double
    ) -> some View {
        // Keep the diffused light softer while dots are present, then bloom richly as they melt away.
        let stagePresence = (0.52 + 0.48 * pureGlowMix + 0.16 * sweepSurge) * reveal * contrastScale
        let orbitAmp = reduceMotion ? 0.0 : (0.55 + 0.45 * pureGlowMix)

        // Lively, clearly perceptible aurora breathing and counter-orbiting Lissajous motion (~4–6s periods).
        let breath = reduceMotion ? 1.0 : (1.0 + 0.16 * sin(time * 1.18))
        let warmPulse = reduceMotion ? 1.0 : (0.72 + 0.42 * (0.5 + 0.5 * sin(time * 1.36)))
        let coolPulse = reduceMotion ? 1.0 : (0.72 + 0.42 * (0.5 + 0.5 * cos(time * 1.14 + 0.7)))
        let ribbonPulse = reduceMotion ? 0.0 : (0.58 + 0.52 * (0.5 + 0.5 * sin(time * 1.62 - 0.5)))

        let warmX = 0.50 + orbitAmp * (0.24 * sin(time * 1.04) - 0.05 * cos(time * 0.62))
        let warmY = centerYRatio - 0.05 + orbitAmp * (0.095 * sin(time * 1.46 + 0.8))

        let coolX = 0.50 - orbitAmp * (0.25 * cos(time * 0.92 + 0.45))
        let coolY = centerYRatio + 0.05 + orbitAmp * (0.090 * sin(time * 1.24 - 0.4))

        let coreX = 0.50 + orbitAmp * (0.11 * sin(time * 0.82 + 1.2))
        let coreY = centerYRatio + orbitAmp * (0.045 * cos(time * 1.08))

        // Flowing specular sheen that glides across the diffused haze, starting from the dissolve wavefront.
        let idleRibbonX = 0.50 + 0.28 * sin(time * 1.34 - 0.6)
        let sweepWaveX = -0.10 + sweepProgress * 1.20
        let ribbonX = reduceMotion ? 0.50 : (sweepWaveX * (1.0 - pureGlowMix) + idleRibbonX * pureGlowMix)
        let ribbonY = centerYRatio + orbitAmp * (0.065 * cos(time * 1.72 + 0.3))

        let baseRadius = min(max(min(size.width, size.height) * 0.42, 165), 270)
        let coreBreathScale = reduceMotion ? 1.0 : (0.88 + 0.18 * (0.5 + 0.5 * sin(time * 1.12)))
        let warmScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * sin(time * 1.28 + 1.1)))
        let coolScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * cos(time * 1.06 + 0.4)))
        let revealScale = 0.72 + 0.28 * reveal

        let primaryOpacity = (isDark ? 0.28 : 0.19) * stagePresence * breath
        let highlightOpacity = (isDark ? 0.38 : 0.26) * stagePresence * warmPulse
        let deepOpacity = (isDark ? 0.36 : 0.24) * stagePresence * coolPulse
        let ribbonOpacity = (isDark ? 0.32 : 0.23) * stagePresence * ribbonPulse * (0.35 + 0.65 * pureGlowMix + 0.35 * sweepSurge)

        let warmTilt = Angle.degrees(reduceMotion ? -8 : (-10 + 18 * sin(time * 0.78)))
        let coolTilt = Angle.degrees(reduceMotion ? 10 : (12 + 16 * cos(time * 0.72)))
        let ribbonTilt = Angle.degrees(reduceMotion ? 0 : (20 * sin(time * 0.94)))

        return ZStack {
            // Warm highlight aurora lobe (analogous magenta/bright crest orbiting in a Lissajous arc)
            RadialGradient(
                stops: [
                    .init(color: palette.highlight.color(opacity: highlightOpacity), location: 0.0),
                    .init(color: palette.highlight.color(opacity: highlightOpacity * 0.52), location: 0.42),
                    .init(color: palette.highlight.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: warmX, y: warmY),
                startRadius: 4,
                endRadius: baseRadius * 0.96 * warmScale
            )
            .scaleEffect(x: 1.24, y: 0.84, anchor: UnitPoint(x: warmX, y: warmY))
            .rotationEffect(warmTilt, anchor: UnitPoint(x: warmX, y: warmY))

            // Cool deep companion lobe (counter-orbiting resonant anchor for visible hue interplay)
            RadialGradient(
                stops: [
                    .init(color: palette.deep.color(opacity: deepOpacity), location: 0.0),
                    .init(color: palette.deep.color(opacity: deepOpacity * 0.50), location: 0.44),
                    .init(color: palette.deep.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: coolX, y: coolY),
                startRadius: 4,
                endRadius: baseRadius * 1.02 * coolScale
            )
            .scaleEffect(x: 1.22, y: 0.86, anchor: UnitPoint(x: coolX, y: coolY))
            .rotationEffect(coolTilt, anchor: UnitPoint(x: coolX, y: coolY))

            // Breathing central brand core anchored behind the composer
            RadialGradient(
                stops: [
                    .init(color: palette.primary.color(opacity: primaryOpacity), location: 0.0),
                    .init(color: palette.primary.color(opacity: primaryOpacity * 0.48), location: 0.46),
                    .init(color: palette.primary.color(opacity: 0), location: 1.0),
                ],
                center: UnitPoint(x: coreX, y: coreY),
                startRadius: 6,
                endRadius: baseRadius * 1.06 * coreBreathScale
            )

            // Gliding luminous sheen ribbon that sweeps across the diffused light
            if ribbonOpacity > 0.004 {
                RadialGradient(
                    stops: [
                        .init(color: palette.highlight.color(opacity: ribbonOpacity), location: 0.0),
                        .init(color: palette.primary.color(opacity: ribbonOpacity * 0.52), location: 0.42),
                        .init(color: palette.highlight.color(opacity: 0), location: 1.0),
                    ],
                    center: UnitPoint(x: ribbonX, y: ribbonY),
                    startRadius: 2,
                    endRadius: baseRadius * 0.72
                )
                .scaleEffect(x: 1.48, y: 0.64, anchor: UnitPoint(x: ribbonX, y: ribbonY))
                .rotationEffect(ribbonTilt, anchor: UnitPoint(x: ribbonX, y: ribbonY))
            }
        }
        .scaleEffect(revealScale, anchor: UnitPoint(x: 0.5, y: centerYRatio))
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
            let maxRadius: CGFloat = 3.85

            let cols = Int(ceil(size.width / colStep)) + 2
            let rows = Int(ceil(size.height / rowStep)) + 2

            let aspectY = Double(size.height / size.width)
            let front = reveal * 0.96
            let crestDecay = 1.0 - reveal * 0.68

            // Crisp left-to-right undulating luminous sweep that slices through and clears the dots cleanly.
            let sweepX = -0.14 + sweepProgress * 1.38
            let sweepActive = sweepProgress > 0.001 && sweepProgress < 0.999

            for row in 0..<rows {
                let py = CGFloat(row) * rowStep
                let ny = Double(py / size.height)
                let dy = (ny - centerYRatio) / 0.34
                if abs(dy) >= 1.16 { continue }

                let xOffset: CGFloat = (row & 1) == 1 ? colStep * 0.5 : 0
                let bayerRow = (row & 3) * 4
                let rowWaveBend = 0.048 * sin(ny * 7.5 - time * 4.2) + (ny - centerYRatio) * 0.14

                for col in 0..<cols {
                    let px = CGFloat(col) * colStep + xOffset - colStep * 0.5
                    if px < -maxRadius || px > size.width + maxRadius { continue }
                    let nx = Double(px / size.width)

                    // Tight, decisive dissolve directly behind the wave crest with zero lingering tail.
                    let sweptCoord = nx + rowWaveBend
                    let dissolveMask = Self.smoothstep(edge0: sweepX - 0.10, edge1: sweepX + 0.01, x: sweptCoord)
                    if dissolveMask <= 0.004 { continue }

                    // Symmetrical elliptical halo centered behind the composer.
                    let dx = (nx - 0.50) / 0.56
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist >= 1.15 { continue }

                    // Organic radial unfurl outward from the center behind the composer.
                    let ox = (nx - 0.50) * 1.15
                    let oy = (ny - centerYRatio) * aspectY * 1.15
                    let rawOriginDist = sqrt(ox * ox + oy * oy)
                    let angle = atan2(oy, ox)
                    let organicRipple = 0.042 * sin(angle * 3.0 + 0.6) + 0.024 * cos(angle * 5.0 - 0.9)
                    let originDist = max(0.0, rawOriginDist + organicRipple)
                    let cellReveal = Self.smoothstep(edge0: originDist - 0.20, edge1: originDist + 0.04, x: front)
                    if cellReveal <= 0.002 { continue }

                    let dome = pow(max(0.0, 1.0 - dist), 1.52)

                    // Focused luminous wave crest right ahead of the clean dissolve edge.
                    let dxSweep = sweptCoord - sweepX
                    let waveCrest = sweepActive ? exp(-(dxSweep * dxSweep) * 52.0) : 0.0

                    // Living starlight shimmer + diagonal micro-ripple while dots are visible.
                    let cellPhase = Double((col &* 73 ^ row &* 151) & 255) * (Double.pi * 2.0 / 256.0)
                    let diagRipple = 0.09 * sin(nx * 9.5 - time * 4.2 + ny * 4.8)
                    let twinkle = 0.11 * sin(time * 3.4 + cellPhase) + diagRipple

                    // Crisp luminous bloom crest with subtle scale overshoot as the lattice unfurls.
                    let frontDelta = front - originDist
                    let revealCrest = exp(-(frontDelta * frontDelta) * 26.0) * 0.34 * crestDecay

                    // 4x4 ordered Bayer matrix softens the outer fringe with authentic halftone texture.
                    let bayer = Self.bayer4x4[bayerRow + (col & 3)] - 0.5
                    let fringeFactor = 0.35 + 0.65 * (1.0 - dome)
                    let baseField = dome + twinkle * dome + revealCrest + waveCrest * 0.52 * (0.35 + 0.65 * dome)
                    let dithered = baseField + bayer * 0.12 * fringeFactor
                    let strength = min(max(dithered * cellReveal * dissolveMask, 0.0), 1.0)
                    if strength < 0.048 { continue }

                    // Elastic pop on bloom/wave crests, snapping cleanly down as dissolveMask closes.
                    let dissolvePinch = pow(dissolveMask, 0.65)
                    let crestScale = (1.0 + revealCrest * 0.24 + waveCrest * 0.34) * dissolvePinch
                    let radius = maxRadius * CGFloat(pow(strength, 0.76) * crestScale)
                    if radius < 0.50 { continue }

                    // Subtle living float + fluid arc glide as the luminous wave sweeps across.
                    let floatX = sin(time * 2.3 + cellPhase) * 0.9 * dome
                    let floatY = cos(time * 2.7 + cellPhase * 1.3) * 1.1 * dome
                    let sweepLift = waveCrest * (6.5 + 2.5 * sin(nx * 11.0 - time * 4.0))
                    let drawX = px + CGFloat(floatX + waveCrest * 11.0)
                    let drawY = py + CGFloat(floatY - sweepLift)

                    // Sweep crest & reveal crest illuminate dots toward the bright highlight hue.
                    let spatialGrad = 0.48 * nx + 0.38 * (ny - centerYRatio + 0.5)
                    let colorT = max(0.0, spatialGrad - waveCrest * 0.62 - revealCrest * 0.35)
                    let luminousBoost = 1.0 + waveCrest * 0.48 + revealCrest * 0.30
                    let alpha: Double
                    if isDark {
                        alpha = min((0.09 + 0.46 * pow(strength, 0.88)) * luminousBoost, 0.72) * contrastScale
                    } else {
                        alpha = min((0.05 + 0.24 * pow(strength, 0.96)) * luminousBoost, 0.42) * contrastScale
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
        if r < 1.30 {
            // Crisp diamond for tiny fringe dots.
            path.move(to: CGPoint(x: cx, y: cy - r))
            path.addLine(to: CGPoint(x: cx + r, y: cy))
            path.addLine(to: CGPoint(x: cx, y: cy + r))
            path.addLine(to: CGPoint(x: cx - r, y: cy))
            path.closeSubpath()
            return path
        }

        // Concave 4-pointed sparkle star matching halftone dot-matrix aesthetics.
        let waist = r * CGFloat(0.24 + 0.14 * (1.0 - strength))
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

    /// Brisk ease-in with a clean, non-stalling finish so the sweep clears the lattice decisively.
    private static func crispSweep(_ x: Double) -> Double {
        let t = min(max(x, 0.0), 1.0)
        return t * t * (1.85 - 0.85 * t)
    }

    private static let bayer4x4: [Double] = [
         0.0 / 16.0,  8.0 / 16.0,  2.0 / 16.0, 10.0 / 16.0,
        12.0 / 16.0,  4.0 / 16.0, 14.0 / 16.0,  6.0 / 16.0,
         3.0 / 16.0, 11.0 / 16.0,  1.0 / 16.0,  9.0 / 16.0,
        15.0 / 16.0,  7.0 / 16.0, 13.0 / 16.0,  5.0 / 16.0,
    ]
}
