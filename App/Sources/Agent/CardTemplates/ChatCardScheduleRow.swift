import SwiftUI
import Theme

/// Confirmations show every line. Result cards keep long event titles and locations compact.
struct ChatCardScheduleRow: View {
    let title: String
    var time: String?
    var date: String?
    var location: String?
    var locationLines = 2
    var expanded = false

    var body: some View {
        ChatCardDetailRow {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineSpacing(5)
                    .lineLimit(expanded ? nil : 2)
                    .frame(maxWidth: .infinity, minHeight: expanded ? nil : ChatCardTokens.bodyLineHeight, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if time?.isEmpty == false || date?.isEmpty == false {
                ChatCardTimeDateRow(time: time, date: date, compact: !expanded)
                    .frame(minHeight: ChatCardTokens.headingLineHeight)
            }
            if let location, !location.isEmpty {
                ChatCardDetailText(text: location, lines: expanded ? nil : locationLines)
            }
        }
    }
}

struct ChatCardTimeDateRow: View {
    let time: String?
    let date: String?
    var size: CGFloat = 16
    var weight: Font.Weight = .medium
    var color = ThemeColor.kText
    var strikethrough = false
    var compact = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            if let time, !time.isEmpty {
                label(time).fixedSize(horizontal: true, vertical: false)
            }
            if time?.isEmpty == false && date?.isEmpty == false {
                Rectangle()
                    .fill(ThemeColor("borderPrimary"))
                    .frame(width: ChatCardTokens.dividerHeight, height: compact ? size : max(12, size - 1))
            }
            if let date, !date.isEmpty {
                label(date)
            }
            Spacer(minLength: 0)
        }
    }

    private func label(_ value: String) -> some View {
        Text(value)
            .font(.system(size: size, weight: weight))
            .monospacedDigit()
            .strikethrough(strikethrough, color: color.color(for: scheme))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(compact ? 0.85 : 1)
    }
}
