import SwiftUI

/// Theme-tinted halftone/dither glow centered behind the empty-chat hero greeting and composer.
/// On appearance, blooms crisply outward from the center, holds a brief airy shimmer,
/// then cleanly snaps out in place via Bayer-staggered starlight dissipation as an
/// independent multi-lobe diffused aurora glow blooms smoothly behind the hero.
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
            let composerCardHeight = max(AgentLayout.singleLineComposerHeight, composerHeight - AgentLayout.composerBottomPadding)
            let heroHeight = AgentLayout.emptyGreetingHeight + AgentLayout.emptyGreetingGap + composerCardHeight
            let heroCenterFromBottom = composerBottomOffset + AgentLayout.composerBottomPadding + heroHeight * 0.5
            let centerYRatio = size.height > 1
                ? min(max(1.0 - Double(heroCenterFromBottom / size.height), 0.25), 0.78)
                : 0.48

            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
                let elapsed = reduceMotion ? 10.0 : max(0, timeline.date.timeIntervalSince(animationStartDate))
                // Snappy cubic-out bloom synchronized with the greeting typewriter (~0.72s).
                let revealRaw = min(elapsed / 0.72, 1.0)
                let reveal = 1.0 - pow(1.0 - revealRaw, 3.0)
                // Crisp, rapid in-place dissipation (~0.46s) with zero sideways pushing.
                let vanishProgress = reduceMotion ? 1.0 : min(max((elapsed - 0.92) / 0.46, 0.0), 1.0)
                // Diffused aurora blooms cleanly on its own right as the dots clear out.
                let glowBloom = reduceMotion ? 1.0 : Self.smoothstep(edge0: 0.98, edge1: 1.56, x: elapsed)
                let motionTime = reduceMotion ? 0.0 : elapsed

                ZStack {
                    ambientGlow(
                        size: size,
                        palette: palette,
                        isDark: isDark,
                        contrastScale: contrastScale,
                        centerYRatio: centerYRatio,
                        reveal: reveal,
                        glowBloom: glowBloom,
                        time: motionTime
                    )
                    if !reduceMotion && vanishProgress < 0.999 {
                        ditherMatrix(
                            palette: palette,
                            isDark: isDark,
                            contrastScale: contrastScale,
                            centerYRatio: centerYRatio,
                            reveal: reveal,
                            vanishProgress: vanishProgress,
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
        glowBloom: Double,
        time: Double
    ) -> some View {
        // Stay barely perceptible under the crisp dither stars, then bloom cleanly into full aurora flow.
        let stagePresence = (0.14 * reveal + 0.86 * glowBloom) * contrastScale
        let orbitAmp = reduceMotion ? 0.0 : (0.45 + 0.55 * glowBloom)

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

        // Independent gliding luminous sheen ribbon that flows across the diffused aurora.
        let ribbonX = reduceMotion ? 0.50 : (0.50 + 0.28 * sin(time * 1.34 - 0.6))
        let ribbonY = centerYRatio + orbitAmp * (0.065 * cos(time * 1.72 + 0.3))

        let baseRadius = min(max(min(size.width, size.height) * 0.42, 165), 270)
        let coreBreathScale = reduceMotion ? 1.0 : (0.88 + 0.18 * (0.5 + 0.5 * sin(time * 1.12)))
        let warmScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * sin(time * 1.28 + 1.1)))
        let coolScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * cos(time * 1.06 + 0.4)))
        let bloomScale = 0.86 + 0.14 * glowBloom

        let primaryOpacity = (isDark ? 0.28 : 0.19) * stagePresence * breath
        let highlightOpacity = (isDark ? 0.38 : 0.26) * stagePresence * warmPulse
        let deepOpacity = (isDark ? 0.36 : 0.24) * stagePresence * coolPulse
        let ribbonOpacity = (isDark ? 0.32 : 0.23) * stagePresence * ribbonPulse * glowBloom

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
        .scaleEffect(bloomScale, anchor: UnitPoint(x: 0.5, y: centerYRatio))
        .drawingGroup(opaque: false)
    }

    private func ditherMatrix(
        palette: BrandColor.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        centerYRatio: Double,
        reveal: Double,
        vanishProgress: Double,
        time: Double
    ) -> some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, size in
            guard size.width > 1, size.height > 1, reveal > 0.002, vanishProgress < 0.999 else { return }

            // 45°-rotated lattice: horizontal pitch 13 pt, staggered row step 6.5 pt.
            let colStep: CGFloat = 13.0
            let rowStep: CGFloat = 6.5
            let maxRadius: CGFloat = 3.85

            let cols = Int(ceil(size.width / colStep)) + 2
            let rows = Int(ceil(size.height / rowStep)) + 2

            let aspectY = Double(size.height / size.width)
            let front = reveal * 0.96
            let crestDecay = 1.0 - reveal * 0.72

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

                    let bayerVal = Self.bayer4x4[bayerRow + (col & 3)]

                    // Crisp in-place Bayer + radial pop-out: each star shrinks cleanly to zero in ~100ms.
                    let exitMask: Double
                    if vanishProgress > 0.0 {
                        let normDist = min(rawOriginDist / 0.85, 1.0)
                        let exitStart = normDist * 0.42 + bayerVal * 0.34
                        let exitEnd = exitStart + 0.22
                        exitMask = 1.0 - Self.smoothstep(edge0: exitStart, edge1: exitEnd, x: vanishProgress)
                        if exitMask <= 0.005 { continue }
                    } else {
                        exitMask = 1.0
                    }

                    let dome = pow(max(0.0, 1.0 - dist), 1.52)

                    // Delicate in-place starlight shimmer while dots are visible.
                    let cellPhase = Double((col &* 73 ^ row &* 151) & 255) * (Double.pi * 2.0 / 256.0)
                    let twinkle = 0.10 * sin(time * 3.8 + cellPhase)

                    // Crisp luminous bloom crest as the lattice unfurls.
                    let frontDelta = front - originDist
                    let revealCrest = exp(-(frontDelta * frontDelta) * 28.0) * 0.34 * crestDecay

                    // 4x4 ordered Bayer matrix softens the outer fringe with authentic halftone texture.
                    let bayer = bayerVal - 0.5
                    let fringeFactor = 0.35 + 0.65 * (1.0 - dome)
                    let baseField = dome + twinkle * dome + revealCrest
                    let dithered = baseField + bayer * 0.12 * fringeFactor
                    let strength = min(max(dithered * cellReveal, 0.0), 1.0)
                    if strength < 0.048 { continue }

                    // Snap radius crisply down in place during exit; subtle pop on initial bloom crest.
                    let exitScale = pow(exitMask, 0.72)
                    let radius = maxRadius * CGFloat(pow(strength, 0.76) * (1.0 + revealCrest * 0.22) * exitScale)
                    if radius < 0.50 { continue }

                    let spatialGrad = 0.48 * nx + 0.38 * (ny - centerYRatio + 0.5)
                    let colorT = max(0.0, spatialGrad - revealCrest * 0.35)
                    let luminousBoost = 1.0 + revealCrest * 0.30
                    let alpha: Double
                    if isDark {
                        alpha = min((0.09 + 0.46 * pow(strength, 0.88)) * luminousBoost, 0.72) * exitMask * contrastScale
                    } else {
                        alpha = min((0.05 + 0.24 * pow(strength, 0.96)) * luminousBoost, 0.42) * exitMask * contrastScale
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

    private static let bayer4x4: [Double] = [
         0.0 / 16.0,  8.0 / 16.0,  2.0 / 16.0, 10.0 / 16.0,
        12.0 / 16.0,  4.0 / 16.0, 14.0 / 16.0,  6.0 / 16.0,
         3.0 / 16.0, 11.0 / 16.0,  1.0 / 16.0,  9.0 / 16.0,
        15.0 / 16.0,  7.0 / 16.0, 13.0 / 16.0,  5.0 / 16.0,
    ]
}
