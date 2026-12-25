import AppKit
import SwiftUI

/// Neutral halftone/dither glow centered behind the empty-chat hero greeting and composer.
/// On appearance, the dither lattice blooms outward first, the diffused aurora glow expands
/// right behind it, and then the dither stars scatter and dissolve like fireworks into
/// lingering glints — leaving only the soft aurora glow.
struct EmptyComposerDitherBackdrop: View {
    let composerHeight: CGFloat
    var composerBottomOffset: CGFloat = 0
    var revealID: Int = 0

    @State private var animationStartDate: Date = .now
    @State private var windowActive = false
    @State private var introFinished = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let introDuration: TimeInterval = 0.72 + 1.33

    static func shouldAnimate(windowActive: Bool, reduceMotion: Bool, introFinished: Bool) -> Bool {
        windowActive && !reduceMotion && !introFinished
    }

    var body: some View {
        let animate = Self.shouldAnimate(windowActive: windowActive, reduceMotion: reduceMotion, introFinished: introFinished)
        let isDark = colorScheme == .dark
        let palette = SolidWindowPalette.DitherPalette(isDark: isDark)
        let contrastScale: Double = contrast == .increased ? 0.22 : 0.42

        GeometryReader { proxy in
            let size = proxy.size
            let composerCardHeight = max(AgentLayout.singleLineComposerHeight, composerHeight - AgentLayout.composerBottomPadding)
            let heroHeight = AgentLayout.emptyGreetingHeight + AgentLayout.emptyGreetingGap + composerCardHeight
            let heroCenterFromBottom = composerBottomOffset + AgentLayout.composerBottomPadding + heroHeight * 0.5
            let centerYRatio = size.height > 1
                ? min(max(1.0 - Double(heroCenterFromBottom / size.height), 0.25), 0.78)
                : 0.48

            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animate)) { timeline in
                let elapsed = reduceMotion || introFinished ? Self.introDuration
                    : min(Self.introDuration, max(0, timeline.date.timeIntervalSince(animationStartDate)))

                // 1. Dither starlight expands outward first with a velvety cubic-out bloom.
                let revealRaw = min(elapsed / 0.85, 1.0)
                let reveal = 1.0 - pow(1.0 - revealRaw, 3.2)

                // 2. Aurora glow follows closely behind the dither wavefront, expanding outward from the core.
                let glowPresence = reduceMotion ? 1.0 : Self.smootherstep(edge0: 0.18, edge1: 1.28, x: elapsed)
                let glowSpread = reduceMotion ? 1.0 : Self.smootherstep(edge0: 0.22, edge1: 1.48, x: elapsed)
                let orbitUnfurl = reduceMotion ? 0.0 : Self.smootherstep(edge0: 0.36, edge1: 1.72, x: elapsed)
                let ribbonReveal = reduceMotion ? 0.0 : Self.smootherstep(edge0: 0.62, edge1: 1.65, x: elapsed)

                // 3. Dither stars burst and dissipate outward like fireworks into fading sparks.
                let vanishProgress = max((elapsed - 0.72) / 1.33, 0.0)
                let motionTime = reduceMotion ? 0.0 : elapsed

                ZStack {
                    ambientGlow(
                        size: size,
                        palette: palette,
                        isDark: isDark,
                        contrastScale: contrastScale,
                        centerYRatio: centerYRatio,
                        glowPresence: glowPresence,
                        glowSpread: glowSpread,
                        orbitUnfurl: orbitUnfurl,
                        ribbonReveal: ribbonReveal,
                        time: motionTime,
                        useOffscreenGroup: !introFinished && !reduceMotion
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
                .onChange(of: vanishProgress >= 0.999, initial: true) { _, finished in
                    if finished { introFinished = true }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowActivityObserver(isActive: $windowActive))
        .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: revealID, initial: true) { _, _ in
            animationStartDate = .now
            introFinished = reduceMotion
        }
    }

    private func ambientGlow(
        size: CGSize,
        palette: SolidWindowPalette.DitherPalette,
        isDark: Bool,
        contrastScale: Double,
        centerYRatio: Double,
        glowPresence: Double,
        glowSpread: Double,
        orbitUnfurl: Double,
        ribbonReveal: Double,
        time: Double,
        useOffscreenGroup: Bool
    ) -> some View {
        // Smooth, continuous C2 bloom from compact core behind the hero out to full living aurora.
        let stagePresence = glowPresence * contrastScale
        let orbitAmp = reduceMotion ? 0.0 : orbitUnfurl

        // Lively, clearly perceptible aurora breathing and counter-orbiting Lissajous motion (~4–6s periods).
        let breath = reduceMotion ? 1.0 : (1.0 + 0.16 * sin(time * 1.18))
        let warmPulse = reduceMotion ? 1.0 : (0.72 + 0.42 * (0.5 + 0.5 * sin(time * 1.36)))
        let coolPulse = reduceMotion ? 1.0 : (0.72 + 0.42 * (0.5 + 0.5 * cos(time * 1.14 + 0.7)))
        let ribbonPulse = reduceMotion ? 0.0 : (0.58 + 0.52 * (0.5 + 0.5 * sin(time * 1.62 - 0.5)))

        let warmX = 0.50 + orbitAmp * (0.24 * sin(time * 1.04) - 0.05 * cos(time * 0.62))
        let warmY = centerYRatio - 0.05 * orbitAmp + orbitAmp * (0.095 * sin(time * 1.46 + 0.8))

        let coolX = 0.50 - orbitAmp * (0.25 * cos(time * 0.92 + 0.45))
        let coolY = centerYRatio + 0.05 * orbitAmp + orbitAmp * (0.090 * sin(time * 1.24 - 0.4))

        let coreX = 0.50 + orbitAmp * (0.11 * sin(time * 0.82 + 1.2))
        let coreY = centerYRatio + orbitAmp * (0.045 * cos(time * 1.08))

        // Independent gliding luminous sheen ribbon that flows across the diffused aurora.
        let ribbonX = reduceMotion ? 0.50 : (0.50 + orbitAmp * 0.28 * sin(time * 1.34 - 0.6))
        let ribbonY = centerYRatio + orbitAmp * (0.065 * cos(time * 1.72 + 0.3))

        let baseRadius = min(max(min(size.width, size.height) * 0.42, 165), 270)
        let coreBreathScale = reduceMotion ? 1.0 : (0.88 + 0.18 * (0.5 + 0.5 * sin(time * 1.12)))
        let warmScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * sin(time * 1.28 + 1.1)))
        let coolScale = reduceMotion ? 1.0 : (0.86 + 0.22 * (0.5 + 0.5 * cos(time * 1.06 + 0.4)))
        // Genuine outward radial diffusion following the dither wave (from tight core 0.22x to full 1.0x).
        let bloomScale = 0.22 + 0.78 * (1.0 - pow(1.0 - glowSpread, 2.2))

        let primaryOpacity = (isDark ? 0.28 : 0.19) * stagePresence * breath
        let highlightOpacity = (isDark ? 0.38 : 0.26) * stagePresence * warmPulse
        let deepOpacity = (isDark ? 0.36 : 0.24) * stagePresence * coolPulse
        let ribbonOpacity = (isDark ? 0.32 : 0.23) * stagePresence * ribbonPulse * ribbonReveal

        let warmTilt = Angle.degrees(reduceMotion ? -8 : (-10 + 18 * sin(time * 0.78)))
        let coolTilt = Angle.degrees(reduceMotion ? 10 : (12 + 16 * cos(time * 0.72)))
        let ribbonTilt = Angle.degrees(reduceMotion ? 0 : (20 * sin(time * 0.94)))

        return ZStack {
            // Orbiting highlight
            RadialGradient(
                stops: [
                    .init(color: palette.highlight.opacity(highlightOpacity), location: 0.0),
                    .init(color: palette.highlight.opacity(highlightOpacity * 0.52), location: 0.42),
                    .init(color: palette.highlight.opacity(0), location: 1.0),
                ],
                center: UnitPoint(x: warmX, y: warmY),
                startRadius: 4,
                endRadius: baseRadius * 0.96 * warmScale
            )
            .scaleEffect(x: 1.24, y: 0.84, anchor: UnitPoint(x: warmX, y: warmY))
            .rotationEffect(warmTilt, anchor: UnitPoint(x: warmX, y: warmY))

            // Counter-orbiting shadow
            RadialGradient(
                stops: [
                    .init(color: palette.deep.opacity(deepOpacity), location: 0.0),
                    .init(color: palette.deep.opacity(deepOpacity * 0.50), location: 0.44),
                    .init(color: palette.deep.opacity(0), location: 1.0),
                ],
                center: UnitPoint(x: coolX, y: coolY),
                startRadius: 4,
                endRadius: baseRadius * 1.02 * coolScale
            )
            .scaleEffect(x: 1.22, y: 0.86, anchor: UnitPoint(x: coolX, y: coolY))
            .rotationEffect(coolTilt, anchor: UnitPoint(x: coolX, y: coolY))

            // Breathing central glow anchored behind the composer
            RadialGradient(
                stops: [
                    .init(color: palette.primary.opacity(primaryOpacity), location: 0.0),
                    .init(color: palette.primary.opacity(primaryOpacity * 0.48), location: 0.46),
                    .init(color: palette.primary.opacity(0), location: 1.0),
                ],
                center: UnitPoint(x: coreX, y: coreY),
                startRadius: 6,
                endRadius: baseRadius * 1.06 * coreBreathScale
            )

            // Gliding luminous sheen ribbon that sweeps across the diffused light
            if ribbonOpacity > 0.004 {
                RadialGradient(
                    stops: [
                        .init(color: palette.highlight.opacity(ribbonOpacity), location: 0.0),
                        .init(color: palette.primary.opacity(ribbonOpacity * 0.52), location: 0.42),
                        .init(color: palette.highlight.opacity(0), location: 1.0),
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
        .modifier(OptionalOffscreenDrawingGroup(active: useOffscreenGroup))
    }

    private struct OptionalOffscreenDrawingGroup: ViewModifier {
        let active: Bool

        func body(content: Content) -> some View {
            if active {
                content.drawingGroup(opaque: false)
            } else {
                content
            }
        }
    }

    private func ditherMatrix(
        palette: SolidWindowPalette.DitherPalette,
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

            let centerPxX = size.width * 0.50
            let centerPxY = size.height * CGFloat(centerYRatio)
            let aspectY = Double(size.height / size.width)
            let front = reveal * 1.04
            let crestDecay = 1.0 - reveal * 0.76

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
                    let cellReveal = Self.smoothstep(edge0: originDist - 0.22, edge1: originDist + 0.04, x: front)
                    if cellReveal <= 0.002 { continue }

                    let bayerVal = Self.bayer4x4[bayerRow + (col & 3)]
                    let cellPhase = Double((col &* 73 ^ row &* 151) & 255) * (Double.pi * 2.0 / 256.0)

                    // Firework dissipation: staggered center-outward scatter with air drag,
                    // subtle gravity arc, brief ember flash, and delicate lingering sparks.
                    var drawX = px
                    var drawY = py
                    var exitOpacity = 1.0
                    var exitScale = 1.0
                    var sparkFlare = 0.0
                    var sparkShimmer = 1.0

                    if vanishProgress > 0.0 {
                        let seed = Self.cellHash(col: col, row: row)
                        let hash1 = Double(seed & 0xFF) / 255.0
                        let hash2 = Double((seed >> 8) & 0xFF) / 255.0
                        let hash3 = Double((seed >> 16) & 0xFF) / 255.0

                        let normDist = min(rawOriginDist / 0.88, 1.0)
                        let isLingeringSpark = hash3 > 0.82

                        // Max burstStart (0.65) + max burstDuration (0.35) == 1.00,
                        // guaranteeing every star completes its fade cleanly before unmount.
                        let burstStart = normDist * 0.22
                            + bayerVal * 0.18
                            + hash1 * 0.16
                            + (isLingeringSpark ? 0.09 : 0.0)
                        let burstDuration = isLingeringSpark
                            ? (0.28 + hash2 * 0.07)
                            : (0.22 + hash2 * 0.07)

                        let localP = min(max((vanishProgress - burstStart) / burstDuration, 0.0), 1.0)
                        if localP >= 0.999 { continue }

                        if localP > 0.0 {
                            // Outward radial unit vector from hero center.
                            let vx = Double(px - centerPxX)
                            let vy = Double(py - centerPxY)
                            let vLen = sqrt(vx * vx + vy * vy)
                            let dirX: Double
                            let dirY: Double
                            if vLen > 0.5 {
                                dirX = vx / vLen
                                dirY = vy / vLen
                            } else {
                                dirX = cos(cellPhase)
                                dirY = sin(cellPhase)
                            }

                            // Air-resistance ease-out: lively initial outward scatter that floats to rest.
                            let burstEase = 1.0 - pow(1.0 - localP, 2.6)
                            let radialTravel = (11.0 + 26.0 * normDist)
                                * (0.68 + 0.64 * hash2)
                                * (isLingeringSpark ? 1.25 : 1.0)
                            let tangentJitter = (hash1 - 0.5) * 9.0 * burstEase
                            let gravityDrop = (4.5 + 9.5 * hash3) * localP * localP

                            drawX = px + CGFloat(dirX * radialTravel * burstEase - dirY * tangentJitter)
                            drawY = py + CGFloat(dirY * radialTravel * burstEase + dirX * tangentJitter + gravityDrop)

                            // Brief bright ember pop right as the star ignites into dissipation.
                            let flarePhase = min(localP / 0.28, 1.0)
                            sparkFlare = sin(flarePhase * Double.pi) * (isLingeringSpark ? 1.2 : 0.85)

                            // Delicate rapid scintillation for lingering firework sparks as they burn out.
                            if isLingeringSpark {
                                let twinkleWave = 0.65 + 0.35 * sin(time * 16.0 + cellPhase * 3.0)
                                sparkShimmer = 1.0 - localP * 0.35 + localP * 0.35 * twinkleWave
                            }

                            // Smoothly taper size and opacity down to a pinpoint glint.
                            let sizeTaper = pow(max(0.0, 1.0 - localP), 1.15)
                            exitScale = sizeTaper * (1.0 + 0.24 * sparkFlare)
                            exitOpacity = (1.0 - Self.smootherstep(edge0: 0.10, edge1: 1.0, x: localP)) * sparkShimmer
                            if exitOpacity <= 0.004 || exitScale <= 0.02 { continue }
                        }
                    }

                    let dome = pow(max(0.0, 1.0 - dist), 1.52)

                    // Delicate in-place starlight shimmer while dots are visible.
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

                    let radius = maxRadius * CGFloat(pow(strength, 0.76) * (1.0 + revealCrest * 0.22) * exitScale)
                    if radius < 0.42 { continue }

                    let spatialGrad = 0.48 * nx + 0.38 * (ny - centerYRatio + 0.5)
                    // Nudge spark color slightly toward the highlight during the ember flash.
                    let colorT = max(0.0, spatialGrad - revealCrest * 0.35 - sparkFlare * 0.32)
                    let luminousBoost = 1.0 + revealCrest * 0.30 + sparkFlare * 0.42
                    let alpha: Double
                    if isDark {
                        alpha = min((0.09 + 0.46 * pow(strength, 0.88)) * luminousBoost, 0.78) * exitOpacity * contrastScale
                    } else {
                        alpha = min((0.05 + 0.24 * pow(strength, 0.96)) * luminousBoost, 0.48) * exitOpacity * contrastScale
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

    private static func smootherstep(edge0: Double, edge1: Double, x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    private static func cellHash(col: Int, row: Int) -> UInt32 {
        var h = UInt32(truncatingIfNeeded: col &* 374_761_393 &+ row &* 668_265_263)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return h ^ (h >> 16)
    }

    private static let bayer4x4: [Double] = [
         0.0 / 16.0,  8.0 / 16.0,  2.0 / 16.0, 10.0 / 16.0,
        12.0 / 16.0,  4.0 / 16.0, 14.0 / 16.0,  6.0 / 16.0,
         3.0 / 16.0, 11.0 / 16.0,  1.0 / 16.0,  9.0 / 16.0,
        15.0 / 16.0,  7.0 / 16.0, 13.0 / 16.0,  5.0 / 16.0,
    ]
}

/// AppKit-hosted windows cannot rely on SwiftUI scenePhase. Observe only the hosting window.
struct WindowActivityObserver: NSViewRepresentable {
    @Binding var isActive: Bool

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        view.activity = $isActive
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        nsView.activity = $isActive
    }

    final class ObserverNSView: NSView {
        var activity: Binding<Bool>?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            let center = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification] {
                if let window { center.removeObserver(self, name: name, object: window) }
                if let newWindow { center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: newWindow) }
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                center.removeObserver(self, name: name, object: NSApp)
                if newWindow != nil { center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: NSApp) }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Defer binding writes until SwiftUI finishes attaching the representable.
            Task { @MainActor [weak self] in self?.refresh(nil) }
        }

        @objc private func refresh(_ notification: Notification?) {
            let active = NSApp.isActive && window?.isKeyWindow == true && window?.occlusionState.contains(.visible) == true
            if activity?.wrappedValue != active { activity?.wrappedValue = active }
        }
    }
}

/// Observes whether the hosting AppKit window is actually visible on screen (including unfocused
/// floating panels), pausing animations only when occluded, miniaturized, hidden, or closed.
struct WindowVisibilityObserver: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        view.visibility = $isVisible
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        nsView.visibility = $isVisible
    }

    final class ObserverNSView: NSView {
        var visibility: Binding<Bool>?

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            let center = NotificationCenter.default
            let windowNotifications: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification,
            ]
            for name in windowNotifications {
                if let window { center.removeObserver(self, name: name, object: window) }
                if let newWindow { center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: newWindow) }
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                center.removeObserver(self, name: name, object: NSApp)
                if newWindow != nil { center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: NSApp) }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in self?.refresh(nil) }
        }

        @objc private func refresh(_ notification: Notification?) {
            let forceHidden = notification?.name == NSWindow.willMiniaturizeNotification
                || notification?.name == NSWindow.willCloseNotification
                || notification?.name == NSApplication.didHideNotification
            let visible: Bool
            if forceHidden || NSApp.isHidden {
                visible = false
            } else if let window {
                visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
            } else {
                visible = false
            }
            if visibility?.wrappedValue != visible { visibility?.wrappedValue = visible }
        }
    }
}
