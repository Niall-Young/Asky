import SwiftUI

struct DSVisualPickerBlock<Value: Hashable, Thumbnail: View>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var inline = false
    @ViewBuilder var thumbnail: (Value, Bool) -> Thumbnail

    var body: some View {
        let layout = inline ? AnyLayout(HStackLayout(alignment: .top, spacing: DSSpacing.lg))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: DSSpacing.sm))
        DSFormCardBlock {
            layout {
                DSLabel(title).dsTextStyle(.cellTitle)
                if inline { Spacer(minLength: DSSpacing.none) }
                HStack(spacing: DSSpacing.lg) {
                    ForEach(options, id: \.0) { value, label in
                        let selected = selection == value
                        if !inline && value != options.first?.0 { Spacer(minLength: DSSpacing.none) }
                        Button { selection = value } label: {
                            VStack(spacing: DSSpacing.xs) {
                                thumbnail(value, selected)
                                DSLabel(label).dsTextStyle(.caption, color: selected ? DSColor.Text.primary : DSColor.Text.tertiary)
                                    .padding(.horizontal, DSSpacing.accessoryGap)
                                    .background(inline && selected ? DSColor.Surface.pickerSelection : DSColor.Border.none,
                                                in: DSRadius.shape(DSRadius.sm))
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.pressless).dsControlFocus().accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }.padding(DSSpacing.md)
        }
    }
}

struct DSGridThumbnail: View {
    let columns: Int
    let selected: Bool

    var body: some View {
        let shape = DSRadius.shape(DSRadius.xl)
        Canvas { context, size in
            guard columns > 1 else { return }
            for index in 1..<columns {
                let coordinate = size.width * CGFloat(index) / CGFloat(columns)
                var lines = Path()
                lines.move(to: CGPoint(x: 0, y: coordinate))
                lines.addLine(to: CGPoint(x: size.width, y: coordinate))
                lines.move(to: CGPoint(x: coordinate, y: 0))
                lines.addLine(to: CGPoint(x: coordinate, y: size.height))
                context.stroke(lines, with: .color(DSColor.Border.strong),
                               style: StrokeStyle(lineWidth: DSBorderWidth.thin, dash: [DSBorderWidth.regular, DSBorderWidth.regular]))
            }
        }
        .frame(width: DSSizing.gridSize, height: DSSizing.gridSize)
        .background(selected ? DSColor.Surface.pickerSelection : DSColor.Border.none)
        .clipShape(shape).overlay { shape.strokeBorder(DSColor.Border.strong, lineWidth: DSBorderWidth.regular) }
    }
}

struct DSMetricOverviewBlock: View {
    struct Metric {
        let title: String
        let value: String
        var unit = ""
    }

    let title: String
    @Binding var period: String
    let periods: [String]
    @Binding var tab: String
    let tabs: [String]
    let metrics: [Metric]
    @Environment(\.displayScale) private var scale

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xs) {
                DSLabel(title).dsTextStyle(.sectionHeader)
                DSSelect(selection: $period, options: periods.map { ($0, $0) })
                Spacer()
                DSSegmentedControl(selection: $tab, options: tabs.map { ($0, $0) })
            }.padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
            DSFormCardBlock {
                HStack(spacing: DSSpacing.none) {
                    ForEach(metrics.indices, id: \.self) { index in
                        let metric = metrics[index]
                        if index > 0 { DSColor.Border.divider.frame(width: 1 / scale).padding(.vertical, DSSpacing.lg) }
                        VStack(spacing: DSSpacing.xs) {
                            DSLabel(metric.title).dsTextStyle(.caption, color: DSColor.Text.tertiary)
                            HStack(alignment: .firstTextBaseline, spacing: DSSpacing.xs) {
                                DSLabel(metric.value).dsTextStyle(.metricValue).monospacedDigit()
                                if !metric.unit.isEmpty {
                                    DSLabel(metric.unit).dsTextStyle(.pageTitle, color: DSColor.Text.quaternary)
                                }
                            }.lineLimit(1).minimumScaleFactor(0.7)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: DSSizing.metricHeight)
            }
        }
    }
}
