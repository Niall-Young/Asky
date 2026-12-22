import AppKit
import SwiftUI
import Theme

struct OnboardingWelcome: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { frame in
            let time = reduceMotion ? 1.5 : frame.date.timeIntervalSince(start)
            let arrival = UnitCurve.easeOut.value(at: min(1, max(0, time / 0.72)))
            let title = UnitCurve.easeOut.value(at: min(1, max(0, (time - 0.16) / 0.5)))
            VStack(spacing: 0) {
                artwork(time: time, arrival: arrival)
                    .frame(height: 198)
                    .accessibilityHidden(true)
                caption
                    .offset(y: 16 * (1 - title))
                    .opacity(title)
            }
        }
    }

    private func artwork(time: Double, arrival: Double) -> some View {
        let lift = sin(time * 1.65)
        return ZStack {
            OnboardingWings(time: time, arrival: arrival)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit()
                .frame(width: 132, height: 132)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 4)
                .shadow(color: BrandColor.blue.tint.opacity(0.38), radius: 18, y: 12)
                .scaleEffect(0.68 + 0.32 * arrival)
                .rotationEffect(.degrees(-9 * (1 - arrival)))
                .offset(y: 36 * (1 - arrival) - 4 * lift)
                .opacity(min(1, arrival * 2.5))
        }
    }

    private var caption: some View {
        VStack(spacing: 0) {
            OnboardingTitle(title: L10n.text("欢迎使用 Asky"),
                            detail: L10n.text("用一个快捷键搜索文件、查看剪贴板或与 AI 对话"), hero: true)
            HStack(spacing: 6) {
                Image("Settings-permissions").resizable().frame(width: 15, height: 15)
                    .accessibilityHidden(true)
                Text(L10n.text("搜索和剪贴板可离线使用，数据仅保存在本机"))
            }
            .font(.system(size: 12))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.top, 24)
        }
        .frame(maxWidth: 630)
        .multilineTextAlignment(.center)
    }
}

/// Mirrored folds follow the two inward-facing strokes of the Asky mark.
private struct OnboardingWings: View {
    let time: Double
    let arrival: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let blue = BrandColor.blue.color(for: scheme)
        ZStack {
            EllipticalGradient(colors: [blue.opacity(0.42), blue.opacity(0.14), .clear])
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for side in [-1.0, 1.0] {
                    var wing = context
                    wing.scaleBy(x: side, y: 1)
                    wing.scaleBy(x: 1, y: 0.15 + 0.85 * arrival)
                    drawWing(in: &wing, phase: time * 0.85 + side * 0.42, width: size.width / 2)
                }
            }
        }
        .frame(height: 236)
        .mask(LinearGradient(colors: [.clear, .black, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }

    private func drawWing(in context: inout GraphicsContext, phase: Double, width: CGFloat) {
        let dark = scheme == .dark
        let bend = 32 * sin(phase)
        let twist = 42 * cos(phase * 1.4)
        for layer in 0..<2 {
            var fold = context
            if layer == 1 { fold.scaleBy(x: 1, y: -0.68) }
            let gradient = SolidWindowPalette.onboardingWing(scheme, reflected: layer == 1)
            let ink = GraphicsContext.Shading.linearGradient(gradient, startPoint: .zero,
                                                              endPoint: CGPoint(x: width, y: 0))
            // Converging strands concentrate the highlights along each fold.
            for i in 0...48 {
                let t = Double(i) / 48
                var path = Path()
                path.move(to: CGPoint(x: 0, y: 20 - 40 * t))
                path.addCurve(to: CGPoint(x: width + 2, y: -102 + 192 * t + twist),
                              control1: CGPoint(x: 144, y: -190 + 306 * t + bend),
                              control2: CGPoint(x: 178 + bend, y: 155 - 265 * t + twist))
                fold.opacity = arrival * (dark ? 0.9 : 0.75) * (1 - 0.92 * t)
                fold.stroke(path, with: ink, lineWidth: i == 0 ? 1.6 : 0.72)
            }
        }
    }
}
