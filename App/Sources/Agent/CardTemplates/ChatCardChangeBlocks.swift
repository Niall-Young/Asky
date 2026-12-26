import SwiftUI
import Theme

enum ChatCardValue: Sendable {
    case text(String, monospaced: Bool)
    case timeDate(time: String?, date: String?)
}

/// Commands and approval values must remain fully readable before the user authorizes them.
struct ChatCardCommandBlock: View {
    let command: String

    var body: some View {
        Text(verbatim: command)
            .font(.system(size: 13.5, weight: .medium, design: .monospaced))
            .foregroundStyle(ThemeColor.kText)
            .lineSpacing(ChatCardTokens.detailSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .chatCardBody(.tintedDataBlock)
    }
}

struct ChatCardChangeRow: View {
    let label: String?
    let value: ChatCardValue
    var previous: ChatCardValue?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ChatCardDetailRow(label: label) {
            if let previous {
                if case let .timeDate(afterTime, afterDate) = value,
                   case let .timeDate(beforeTime, beforeDate) = previous {
                    alignedTimeDateDiff(afterTime: afterTime, afterDate: afterDate,
                                        beforeTime: beforeTime, beforeDate: beforeDate)
                } else {
                    valueView(value, size: 15, weight: .medium, color: .kText, strikethrough: false)
                    valueView(previous, size: 13.5, weight: .regular, color: .kTextSubtlest, strikethrough: true)
                }
            } else {
                valueView(value, size: 14, weight: .medium, color: .kTextSubtle, strikethrough: false)
            }
        }
    }

    @ViewBuilder
    private func valueView(
        _ value: ChatCardValue,
        size: CGFloat,
        weight: Font.Weight,
        color: ThemeColor,
        strikethrough: Bool
    ) -> some View {
        switch value {
        case let .text(text, monospaced):
            Text(text)
                .font(.system(size: size, weight: weight))
                .strikethrough(strikethrough, color: color.color(for: scheme))
                .foregroundStyle(color)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(OptionalMonospacedDigit(enabled: monospaced))
        case let .timeDate(time, date):
            ChatCardTimeDateRow(time: time, date: date, size: size, weight: weight,
                                color: color, strikethrough: strikethrough)
        }
    }

    private func alignedTimeDateDiff(
        afterTime: String?,
        afterDate: String?,
        beforeTime: String?,
        beforeDate: String?
    ) -> some View {
        let hasAnyTime = !(afterTime?.isEmpty ?? true) || !(beforeTime?.isEmpty ?? true)
        let hasAnyDate = !(afterDate?.isEmpty ?? true) || !(beforeDate?.isEmpty ?? true)
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: ChatCardTokens.detailSpacing) {
            alignedTimeDateDiffRow(
                time: afterTime, date: afterDate,
                hasAnyTime: hasAnyTime, hasAnyDate: hasAnyDate,
                weight: .medium, color: ThemeColor.kText, strikethrough: false
            )
            alignedTimeDateDiffRow(
                time: beforeTime, date: beforeDate,
                hasAnyTime: hasAnyTime, hasAnyDate: hasAnyDate,
                weight: .regular, color: ThemeColor.kTextSubtlest, strikethrough: true
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func alignedTimeDateDiffRow(
        time: String?,
        date: String?,
        hasAnyTime: Bool,
        hasAnyDate: Bool,
        weight: Font.Weight,
        color: ThemeColor,
        strikethrough: Bool
    ) -> some View {
        let hasTime = !(time?.isEmpty ?? true)
        let hasDate = !(date?.isEmpty ?? true)
        GridRow {
            if hasAnyTime {
                Text(time ?? "")
                    .font(.system(size: 15, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if hasAnyTime && hasAnyDate {
                Rectangle()
                    .fill(ThemeColor("borderPrimary"))
                    .frame(width: 1, height: 14)
                    .opacity(hasTime && hasDate ? 1 : 0)
            }
            if hasAnyDate {
                Text(date ?? "")
                    .font(.system(size: 15, weight: weight))
                    .monospacedDigit()
                    .strikethrough(strikethrough, color: color.color(for: scheme))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

private struct OptionalMonospacedDigit: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.monospacedDigit()
        } else {
            content
        }
    }
}
