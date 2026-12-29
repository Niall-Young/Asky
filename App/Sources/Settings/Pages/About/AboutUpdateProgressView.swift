import SwiftUI
import Theme
import ToolService

struct AboutUpdateProgressView: View {
    let step: AppUpdateProgress
    let finishing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var visible = true
    @State private var start = Date.now

    private var percent: Int? {
        if case .transferring(let value) = step { return value }
        return 100
    }

    private var label: String {
        switch step {
        case .transferring: L10n.text("正在下载…")
        case .verifying: L10n.text("正在校验…")
        case .unpacking: L10n.text("正在安装…")
        }
    }

    var body: some View {
        let dark = scheme == .dark
        let tint = ThemeColor.kTextPositive.color(for: scheme)
        let reading = percent.map { "\($0)%" } ?? "—"
        HStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !visible)) { time in
                bars(elapsed: time.date.timeIntervalSince(start), tint: tint)
            }
            .frame(width: 117, height: 16)
            Spacer(minLength: 0)
            Rectangle().fill(tint.opacity(0.2)).frame(width: 1, height: 12)
            Text(verbatim: reading)
                .font(Font(DINish.bold(14))).monospacedDigit()
                .foregroundStyle(tint)
                .frame(width: 36, alignment: .trailing)
                .padding(.leading, 6)
        }
        .padding(.horizontal, 14)
        .frame(width: 208, height: SettingsMetrics.controlHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: SolidActionButtonStyle.cornerRadius, style: .continuous)
            shape.fill(tint.opacity(dark ? 0.10 : 0.07))
                .overlay { shape.strokeBorder(tint.opacity(dark ? 0.24 : 0.17), lineWidth: 0.75) }
        }
        .background(WindowVisibilityObserver(isVisible: $visible))
        .onChange(of: finishing) { start = .now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(percent == nil ? "" : reading)
        .accessibilityIdentifier("about-download")
    }

    private func bars(elapsed: TimeInterval, tint: Color) -> some View {
        let completed = Int((Double(percent ?? 0) / 5).rounded())
        let sweep = percent == nil || percent == 100
        let phase = finishing ? min(1, elapsed / 0.32) : (elapsed + 0.5).truncatingRemainder(dividingBy: 1.2) / 1.2
        let crest = sweep ? phase * 26 - 3 : Double(completed) - 1.7 + 0.65 * sin(elapsed * 8)
        let bright = ThemeColor.kTextAccentTeal.color(for: scheme)
        let track = ThemeColor.kText.color(for: scheme).opacity(scheme == .dark ? 0.22 : 0.16)
        return HStack(spacing: 3.5) {
            ForEach(0..<20, id: \.self) { index in
                let lit = index < completed
                let distance = abs(Double(index) - crest)
                let lift = reduceMotion || (!lit && !sweep) ? 0 : max(0, 1 - distance / (sweep ? 3.5 : 2.5))
                let active = lit || lift > 0
                let height = (lit ? 10.5 : 8) + (lit ? 3.5 : 6) * lift
                Capsule(style: .circular)
                    .fill(LinearGradient(colors: active ? [bright, tint] : [track, track],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 2.5, height: height)
                    .shadow(color: bright.opacity(0.48 * lift), radius: 2.5)
                    .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.62), value: lit)
            }
        }
    }
}
