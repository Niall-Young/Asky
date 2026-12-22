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
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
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
        let frame = OnboardingLaunchFrame(time: time)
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
    static let duration = 1.86
    let time: Double

    func ramp(_ start: Double, _ length: Double) -> Double {
        let x = min(1, max(0, (time - start) / length))
        return x * x * (3 - 2 * x)
    }

    var solid: Double { ramp(0.96, 0.15) }
    var lift: Double { ramp(1.12, 0.49) }
    var expansion: Double { 1 - pow(1 - ramp(1.14, 0.68), 2) }
    var background: Double { ramp(1.14, 0.15) }
    var content: Double { ramp(1.61, 0.22) }
    var radius: CGFloat { 55 + (OnboardingView.radius - 55) * expansion }

    func opening(in bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: (bounds.width - 184) * (1 - expansion) / 2,
                       dy: (bounds.height - 110) * (1 - expansion) / 2)
    }
}

struct OnboardingLaunchArt: View {
    var frame = OnboardingLaunchFrame(time: 0)
    private let field: [Glyph]
    private let landing: CGPoint
    private static let span = 240.0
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
            glyphs.append(Glyph(index: i, target: CGPoint(x: x * Self.span, y: y * Self.span), size: screen.size))
        }
        guard !glyphs.isEmpty else { return nil }
        field = glyphs
        landing = CGPoint(x: window.midX - screen.midX, y: screen.midY - window.maxY + OnboardingWelcome.markCenterY)
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [.black.opacity(0.36), .clear], center: .center, startRadius: 32, endRadius: 280)
                .frame(width: 560, height: 560)
                .opacity(frame.ramp(0.22, 0.54) * (1 - frame.background))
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
                .scaleEffect(1 + (Self.span / OnboardingMark.size - 1) * (1 - frame.lift))
                .offset(x: landing.x * frame.lift, y: landing.y * frame.lift)
                .opacity(frame.solid * (1 - frame.content))
        }
        .accessibilityHidden(true)
    }

    private struct Glyph {
        let index: Int
        let target: CGPoint
        let origin: CGPoint
        let delay: Double
        let bend: Double

        init(index: Int, target: CGPoint, size: CGSize) {
            self.index = index
            self.target = target
            // Distribute both halves over the display perimeter with a golden-angle sequence.
            let angle = Double(index) * 2.399963
            let dx = abs(cos(angle)) * (target.x < 0 ? -1 : 1)
            let dy = sin(angle)
            let distance = 0.52 / max(abs(dx) / size.width, abs(dy) / size.height)
            origin = CGPoint(x: dx * distance, y: dy * distance)
            delay = Double((index * 73) % 101) * 0.002
            bend = 0.22 * sin(angle * 3)
        }

        func draw(in context: inout GraphicsContext, letters: [GraphicsContext.ResolvedText], frame: OnboardingLaunchFrame) {
            let outward = frame.time > 1.12
            let progress = outward ? frame.ramp(1.12 + delay * 0.32, 0.54) : frame.ramp(delay, 0.72)
            let intensity = outward ? (1 - progress) * frame.ramp(1.12, 0.1) * 0.68
                                    : frame.ramp(delay, 0.14) * (1 - frame.solid)
            guard intensity > 0.01 else { return }
            let distance = outward ? progress : 1 - progress
            let curl = distance * (1 - distance) * bend
            let point = CGPoint(x: target.x + (origin.x - target.x) * distance - origin.y * curl,
                                y: target.y + (origin.y - target.y) * distance + origin.x * curl)
            let tail = distance * (1 - distance) * (outward ? -0.38 : 0.5)
            let end = CGPoint(x: point.x + origin.x * tail, y: point.y + origin.y * tail)
            let ink = SolidWindowPalette.onboardingSpark(index)
            if abs(tail) > 0.002 {
                var line = Path()
                line.move(to: point)
                line.addLine(to: end)
                context.opacity = intensity * 0.55
                context.stroke(line, with: .linearGradient(Gradient(colors: [ink, ink.opacity(0)]), startPoint: point, endPoint: end),
                               lineWidth: index.isMultiple(of: 5) ? 1.4 : 0.6)
            }
            context.opacity = intensity
            var letter = letters[index % letters.count]
            letter.shading = .color(ink)
            context.draw(letter, at: point)
        }
    }
}
