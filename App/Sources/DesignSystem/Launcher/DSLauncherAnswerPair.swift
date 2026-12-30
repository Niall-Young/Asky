import SwiftUI

struct DSLauncherAnswerPair: View {
    let source: String
    let sourceLabel: String
    let target: String
    let targetLabel: String
    var detail: String?
    var expression: AttributedString?
    var compact = false
    var selected = false
    var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.launcherRow)
        HStack(spacing: DSSpacing.none) {
            column(source, label: sourceLabel, formatted: expression)
            VStack(spacing: DSSpacing.accessoryGap) {
                DSColor.Launcher.divider.frame(width: DSBorderWidth.regular)
                Image(mingCute: "arrow.up", size: DSSizing.compactIcon)
                    .rotationEffect(.degrees(90)).foregroundStyle(DSColor.Text.primary)
                if let detail, !detail.isEmpty {
                    DSLabel(detail).launcherText(.section).foregroundStyle(DSColor.Text.secondary)
                        .monospacedDigit().lineLimit(1)
                }
                DSColor.Launcher.divider.frame(width: DSBorderWidth.regular)
            }
            .frame(width: compact ? DSLauncherSizing.narrowDivider : DSLauncherSizing.wideDivider)
            column(target, label: targetLabel)
        }
        .frame(height: DSLauncherSizing.answer)
        .background(DSColor.Launcher.answer.opacity(selected ? 1 : hovered ? 0.72 : 0.5), in: shape)
        .contentShape(shape).dsMetrics()
        .padding(.bottom, DSSpacing.accessoryGap)
    }

    private func column(_ value: String, label: String, formatted: AttributedString? = nil) -> some View {
        VStack(spacing: DSSpacing.none) {
            Text(formatted ?? AttributedString(value))
                .launcherText(.answer).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.55)
                .frame(maxWidth: .infinity, maxHeight: .infinity).help(value)
            DSLabel(label).launcherText(.section).lineLimit(1)
                .padding(.horizontal, DSSpacing.sm).frame(height: DSLauncherSizing.actionKey)
                .background(DSColor.Launcher.divider, in: DSRadius.shape(DSRadius.sm))
        }
        .foregroundStyle(DSColor.Text.primary)
        .padding(.horizontal, DSSpacing.md).padding(.bottom, DSSpacing.md)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}
