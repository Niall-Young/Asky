import SwiftUI

struct DSLoadingIndicator: View {
    let ink: Color
    @State private var windowVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !windowVisible)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = (min(size.width, size.height) - DSBorderWidth.comet) / 2
                let style = StrokeStyle(lineWidth: DSBorderWidth.comet, lineCap: .round)
                let track = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.stroke(Path(ellipseIn: track), with: .color(ink.opacity(0.12)), style: style)

                let head = time.truncatingRemainder(dividingBy: 1) * 360 - 45
                let sweep = 140 + 70 * sin(time * .pi)
                let tail = Angle.degrees(head - sweep)
                var arc = Path()
                arc.addArc(center: center, radius: radius, startAngle: tail, endAngle: .degrees(head), clockwise: false)
                let gradient = Gradient(stops: [
                    .init(color: ink.opacity(0), location: 0),
                    .init(color: ink, location: sweep / 360),
                    .init(color: ink, location: 0.7),
                    .init(color: ink.opacity(0), location: 1)
                ])
                context.stroke(arc, with: .conicGradient(gradient, center: center, angle: tail), style: style)
            }
        }
        .background(WindowVisibilityObserver(isVisible: $windowVisible))
        .frame(width: DSSizing.indicator, height: DSSizing.indicator)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DSLoadingSheen: View {
    @State private var windowVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !windowVisible)) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                Canvas { context, size in
                    let band = size.width * 0.48
                    let x = (size.width + 2 * band) * phase - band
                    let gradient = Gradient(colors: [.clear, DSColor.Surface.thumb.opacity(0.08), .clear])
                    context.fill(Path(CGRect(origin: .zero, size: size)),
                                 with: .linearGradient(gradient, startPoint: CGPoint(x: x, y: 0),
                                                       endPoint: CGPoint(x: x + band, y: band * 0.35)))
                }
            }
            .background(WindowVisibilityObserver(isVisible: $windowVisible))
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
