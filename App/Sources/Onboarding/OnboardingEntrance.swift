#if DEBUG
import AppKit
import SwiftUI

/// A single clock drives the desktop artwork and the aperture on the real window.
/// The panel never receives clicks, captures the desktop or becomes key.
@MainActor
final class OnboardingEntrance: NSObject {
    private weak var window: NSWindow?
    private var flow: OnboardingFlow?
    private var panel: NSPanel?
    private let aperture = CALayer()
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var host: NSHostingView<OnboardingLaunchArt>?

    func start(window: NSWindow, flow: OnboardingFlow) {
        guard let screen = window.screen, let layer = window.contentView?.layer,
              let art = OnboardingLaunchArt(screen: screen.frame, window: window.frame) else { return }
        self.window = window
        self.flow = flow
        flow.contentOpacity = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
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

        let link = panel.displayLink(target: self, selector: #selector(step(_:)))
        let maximum = screen.maximumFramesPerSecond
        let refresh = Float(maximum > 0 ? maximum : 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refresh), maximum: refresh, preferred: refresh)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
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
        aperture.frame = frame.opening(in: bounds)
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
    static let release = 0.40
    static let duration = 0.90
    private static let timelineLength = 0.78
    static let span = 240.0
    let time: Double

    // Stretch the shared timeline so the glyphs, mark and window stay in sync.
    init(elapsed: Double) {
        time = elapsed / Self.duration * Self.timelineLength
    }

    private func fraction(_ start: Double, _ length: Double) -> Double {
        min(1, max(0, (time - start) / length))
    }

    func ramp(_ start: Double, _ length: Double) -> Double {
        let x = fraction(start, length)
        return x * x * (3 - 2 * x)
    }

    // The glyphs and solid mark share the same compression through the handoff.
    var solid: Double { ramp(0.28, 0.075) }
    var compression: Double { 1 - 0.17 * ramp(Self.release - 0.11, 0.11) }
    @MainActor var markScale: Double {
        let rebound = compression + 0.24 * ramp(Self.release, 0.062)
        let settle = ramp(Self.release + 0.062, 0.16)
        return 1 + (Self.span * rebound / OnboardingMark.size - 1) * (1 - settle)
    }

    // A small overshoot carries the mark above its landing point before it settles.
    var lift: Double {
        let x = fraction(Self.release + 0.03, 0.19)
        return 1 - (1 - x) * (1 - x) * (1 - 1.85 * x)
    }

    var expansion: Double {
        let remaining = 1 - fraction(Self.release, 0.29)
        return 1 - remaining * remaining * remaining * remaining
    }
    var background: Double { ramp(Self.release, 0.055) }
    var content: Double { ramp(0.62, Self.timelineLength - 0.62) }
    var radius: CGFloat { 55 + (OnboardingView.radius - 55) * expansion }

    func opening(in bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: (bounds.width - 184) * (1 - expansion) / 2,
                       dy: (bounds.height - 110) * (1 - expansion) / 2)
    }
}

struct OnboardingLaunchArt: View {
    var frame = OnboardingLaunchFrame(elapsed: 0)
    private let field: [Glyph]
    private let landing: CGPoint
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
        landing = CGPoint(x: window.midX - screen.midX, y: screen.midY - window.maxY + OnboardingWelcome.markCenterY)
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [.black.opacity(0.36), .clear], center: .center, startRadius: 32, endRadius: 280)
                .frame(width: 560, height: 560)
                .opacity(frame.ramp(0, 0.23) * (1 - frame.background))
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
            delay = Double((index * 73) % 101) * 0.0006
            bend = 0.22 * sin(angle * 3)
        }

        // Retain speed until the last few frames of the intake. On release, start at
        // maximum velocity and run the particles past the growing window edge.
        private func distance(at time: Double, outward: Bool) -> Double {
            if outward {
                let elapsed = max(0, time - OnboardingLaunchFrame.release - delay * 0.3)
                let remaining = max(0, 1 - elapsed / (0.245 + delay))
                return 1 - remaining * remaining * remaining
            }
            let x = min(1, max(0, (time - delay) / 0.26))
            let x2 = x * x
            return (1 - x) * (1 + 0.3 * x - 1.3 * x2 * x2 * x)
        }

        private func position(_ distance: Double, compression: Double) -> CGPoint {
            let curl = distance * (1 - distance) * bend
            let weight = (1 - distance) * compression
            return CGPoint(x: target.x * weight + origin.x * distance - origin.y * curl,
                           y: target.y * weight + origin.y * distance + origin.x * curl)
        }

        func draw(in context: inout GraphicsContext, letters: [GraphicsContext.ResolvedText], frame: OnboardingLaunchFrame) {
            let outward = frame.time >= OnboardingLaunchFrame.release
            let distance = distance(at: frame.time, outward: outward)
            let intensity = outward ? frame.ramp(OnboardingLaunchFrame.release + delay * 0.3, 0.025) * (1 - distance * distance)
                                    : frame.ramp(delay, 0.042) * (1 - frame.solid)
            guard intensity > 0.01 else { return }
            let point = position(distance, compression: frame.compression)
            // Use a fixed shutter interval, independent of the display's refresh rate.
            let trail = self.distance(at: frame.time - (outward ? 0.034 : 0.028), outward: outward)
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
#endif
