import SwiftUI
import Theme
import ToolService

struct AboutUpdateProgressView: View {
    let step: AppUpdateProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var percent: Int? {
        if case .transferring(let value) = step { return value }
        return nil
    }

    private var label: String {
        switch step {
        case .transferring: L10n.text("正在下载…")
        case .verifying: L10n.text("正在校验…")
        case .unpacking: L10n.text("正在安装…")
        }
    }

    var body: some View {
        let reading = percent.map { "\($0)%" } ?? "—"
        HStack(spacing: DSSpacing.sm) {
            DSProgressBar(fraction: percent.map { Double($0) / 100 })
                .animation(reduceMotion ? nil : DSSizing.slide, value: percent)
                .frame(width: DSSizing.shortcutColumn)
            DSLabel(reading)
                .font(Font(NSFontManager.shared.convert(DSTypography.Token.metricValue.font,
                                                    toSize: DSTypography.Token.cellTitle.fontSize)))
                .monospacedDigit()
                .foregroundStyle(DSColor.Text.success)
                .frame(width: DSSizing.sliderValue, alignment: .trailing)
        }
        .frame(height: DSSizing.tagHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(percent == nil ? "" : reading)
        .accessibilityIdentifier("about-download")
    }
}
