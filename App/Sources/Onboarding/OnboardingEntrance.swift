import AppKit
import SwiftUI

/// A single clock drives the desktop artwork and the aperture on the real window.
/// The panel never receives clicks, captures the desktop or becomes key.
@MainActor
final class OnboardingEntrance: NSObject {
    @MainActor private final class Target: NSObject {
        weak var entrance: OnboardingEntrance?

        @objc func tick(_ link: CADisplayLink) {
            guard let entrance else { link.invalidate(); return }
            entrance.step(link)
        }
    }

    isolated deinit { finish() }

    private weak var window: NSWindow?
    private var flow: OnboardingFlow?
    private var panel: NSPanel?
    private let aperture = CALayer()
    private var apertureOrigin = CGPoint.zero
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var host: NSHostingView<OnboardingLaunchArt>?

    func start(window: NSWindow, flow: OnboardingFlow) {
        finish()
        guard let screen = window.screen, let layer = window.contentView?.layer,
              let art = OnboardingLaunchArt(screen: screen.frame, window: window.frame) else { return }
        self.window = window
        self.flow = flow
        flow.contentOpacity = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        // The particles converge at the screen center, below the raised window center.
        apertureOrigin = window.convertPoint(fromScreen: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        aperture.backgroundColor = NSColor.black.cgColor
        aperture.cornerCurve = .continuous
        aperture.opacity = 0
        layer.mask = aperture

        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.level = window.level
        let host = NSHostingView(rootView: art)
        host.safeAreaRegions = []
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)
        self.host = host
        self.panel = panel
        window.addChildWindow(panel, ordered: .above)

        let proxy = Target()
        proxy.entrance = self
        let link = panel.displayLink(target: proxy, selector: #selector(Target.tick(_:)))
        let maximum = screen.maximumFramesPerSecond
        let refresh = Float(maximum > 0 ? maximum : 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func step(_ link: CADisplayLink) {
        guard link === self.link else { return }
        guard let window, window.isVisible, let flow, let host,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { finish(); return }
        let start = startTime ?? link.timestamp
        startTime = start
        let time = link.targetTimestamp - start
        guard time < OnboardingLaunchFrame.duration else { finish(); return }
        let frame = OnboardingLaunchFrame(elapsed: time)
        host.rootView.frame = frame
        guard frame.expansion > 0, let bounds = window.contentView?.bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        aperture.frame = frame.opening(in: bounds, from: apertureOrigin)
        aperture.cornerRadius = frame.radius
        aperture.opacity = Float(frame.background)
        CATransaction.commit()
        if frame.content > 0 { flow.contentOpacity = frame.content }
    }

    func finish() {
        link?.invalidate()
        link = nil
        startTime = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        host = nil
        flow?.contentOpacity = 1
        flow = nil
        window?.contentView?.layer?.mask = nil
        window?.hasShadow = true
        window?.ignoresMouseEvents = false
        window?.invalidateShadow()
        window = nil
    }
}

struct OnboardingLaunchFrame {
    static let intake = 0.64
    static let release = intake + 0.21
    static let duration = release + 0.44
    static let span = 240.0
    let elapsed: Double

    // Ease in at the screen edge, then accelerate before braking at the mark.
    static func inwardDistance(at time: Double) -> Double {
        let x = min(1, max(0, time / intake))
        return (1 - x) * (1 - x) * (1 + 1.68 * x + 2 * x * x)
    }

    private func fraction(_ start: Double, _ length: Double) -> Double {
        min(1, max(0, (elapsed - start) / length))
    }

    func ramp(_ start: Double, _ length: Double) -> Double {
        let x = fraction(start, length)
        return x * x * (3 - 2 * x)
    }

    // The glyphs and solid mark share the same compression through the handoff.
    var solid: Double { ramp(Self.intake + 0.06, 0.09) }
    var compression: Double { 1 - 0.17 * ramp(Self.release - 0.13, 0.13) }
    @MainActor var markScale: Double {
        let rebound = compression + 0.24 * ramp(Self.release, 0.072)
        let settle = ramp(Self.release + 0.072, 0.185)
        return 1 + (Self.span * rebound / OnboardingMark.size - 1) * (1 - settle)
    }

    // A small overshoot carries the mark above its landing point before it settles.
    var lift: Double {
        let x = fraction(Self.release + 0.035, 0.22)
        return 1 - (1 - x) * (1 - x) * (1 - 1.85 * x)
    }

    var expansion: Double {
        let remaining = 1 - fraction(Self.release, 0.335)
        return 1 - remaining * remaining * remaining * remaining
    }
    var background: Double { ramp(Self.release, 0.064) }
    var content: Double { ramp(Self.duration - 0.185, 0.185) }
    var radius: CGFloat { 55 + (OnboardingView.radius - 55) * expansion }

    func opening(in bounds: CGRect, from center: CGPoint) -> CGRect {
        let remaining = 1 - expansion
        return bounds.insetBy(dx: (bounds.width - 184) * remaining / 2,
                              dy: (bounds.height - 110) * remaining / 2)
            .offsetBy(dx: (center.x - bounds.midX) * remaining, dy: (center.y - bounds.midY) * remaining)
    }
}

struct OnboardingLaunchArt: View {
    var frame = OnboardingLaunchFrame(elapsed: 0)
    private let field: [Glyph]
    let landing: CGPoint
    private static let alphabet = ["<", ">", "/", "\\", "+", "=", ":", "*"]

    // Sample the bundled mark once, so the character lattice follows its actual silhouette.
    init?(screen: CGRect, window: CGRect) {
        let columns = 40, rows = 30
        guard let image = NSImage(named: "AskyLauncherMark")?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let bitmap = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8,
                                     bytesPerRow: columns, space: nil,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)),
              let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(bitmap) {} }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        var glyphs: [Glyph] = []
        for i in 0..<(columns * rows) where data[i] > 100 {
            let x = (Double(i % columns) + 0.5) / Double(columns) - 0.5
            let y = (Double(i / columns) + 0.5) / Double(rows) - 0.5
            let target = CGPoint(x: x * OnboardingLaunchFrame.span, y: y * OnboardingLaunchFrame.span)
            glyphs.append(Glyph(index: i, target: target, size: screen.size))
        }
        guard !glyphs.isEmpty else { return nil }
        field = glyphs
        landing = CGPoint(x: window.minX - screen.midX + OnboardingLayout.leading
                          + OnboardingLayout.welcomeInset + OnboardingMark.size / 2,
                          y: screen.midY - window.maxY + OnboardingLayout.top(in: window.height) + OnboardingMark.size / 2)
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [.black.opacity(0.36), .clear], center: .center, startRadius: 32, endRadius: 280)
                .frame(width: 560, height: 560)
                .opacity(frame.ramp(0, OnboardingLaunchFrame.intake) * (1 - frame.background))
            Canvas { context, size in
                let letters = Self.alphabet.map {
                    context.resolve(Text($0).font(.system(size: 10, weight: .bold, design: .monospaced)))
                }
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for glyph in field {
                    glyph.draw(in: &context, letters: letters, frame: frame)
                }
            }
            OnboardingMark()
                .scaleEffect(frame.markScale)
                .offset(x: landing.x * frame.lift, y: landing.y * frame.lift)
                // Keep the foreground mark opaque until the panel is removed.
                // Crossfading two identical marks produces a dip to 75% opacity.
                .opacity(frame.solid)
        }
        .accessibilityHidden(true)
    }

    private struct Glyph {
        let index: Int
        let target: CGPoint
        let origin: CGPoint
        let delay: Double
        let bend: Double
        let ink: Color
        let trailGradient: Gradient

        init(index: Int, target: CGPoint, size: CGSize) {
            self.index = index
            self.target = target
            ink = SolidWindowPalette.onboardingSpark(index)
            trailGradient = Gradient(colors: [ink, ink.opacity(0)])
            // Distribute both halves over the display perimeter with a golden-angle sequence.
            let angle = Double(index) * 2.399963
            let dx = abs(cos(angle)) * (target.x < 0 ? -1 : 1)
            let dy = sin(angle)
            let distance = 0.52 / max(abs(dx) / size.width, abs(dy) / size.height)
            origin = CGPoint(x: dx * distance, y: dy * distance)
            delay = Double((index * 73) % 101) * 0.001
            bend = 0.22 * sin(angle * 3)
        }

        // Keep the shorter outward burst independent of the slower intake.
        private func distance(at time: Double, outward: Bool) -> Double {
            if outward {
                let elapsed = max(0, time - OnboardingLaunchFrame.release - delay * 0.21)
                let remaining = max(0, 1 - elapsed / (0.283 + delay * 0.69))
                return 1 - remaining * remaining * remaining
            }
            return OnboardingLaunchFrame.inwardDistance(at: time - delay)
        }

        private func position(_ distance: Double, compression: Double) -> CGPoint {
            let curl = distance * (1 - distance) * bend
            let weight = (1 - distance) * compression
            return CGPoint(x: target.x * weight + origin.x * distance - origin.y * curl,
                           y: target.y * weight + origin.y * distance + origin.x * curl)
        }

        func draw(in context: inout GraphicsContext, letters: [GraphicsContext.ResolvedText], frame: OnboardingLaunchFrame) {
            let outward = frame.elapsed >= OnboardingLaunchFrame.release
            let distance = distance(at: frame.elapsed, outward: outward)
            let intensity = outward ? frame.ramp(OnboardingLaunchFrame.release + delay * 0.21, 0.029) * (1 - distance * distance)
                                    : frame.ramp(delay, 0.042) * (1 - frame.solid)
            guard intensity > 0.01 else { return }
            let point = position(distance, compression: frame.compression)
            // Use a fixed shutter interval, independent of the display's refresh rate.
            let trail = self.distance(at: frame.elapsed - (outward ? 0.039 : 0.046), outward: outward)
            let end = position(trail, compression: frame.compression)
            if abs(distance - trail) > 0.002 {
                var line = Path()
                line.move(to: point)
                line.addLine(to: end)
                context.opacity = intensity * (outward ? 0.78 : 0.58)
                context.stroke(line, with: .linearGradient(trailGradient, startPoint: point, endPoint: end),
                               lineWidth: index.isMultiple(of: 5) ? 1.4 : 0.6)
            }
            context.opacity = intensity
            var letter = letters[index % letters.count]
            letter.shading = .color(ink)
            context.draw(letter, at: point)
        }
    }
}
