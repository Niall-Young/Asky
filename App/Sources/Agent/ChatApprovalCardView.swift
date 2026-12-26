import SwiftUI
import Contracts
import Theme

/// Inline confirmation. Session permissions and resolution stay with ConfirmationCenter.
struct ChatApprovalCardView: View {
    let request: ConfirmationRequest
    var remaining: Int = 0
    var grouping: ChatBubbleGrouping = .solo
    let onResolve: (ConfirmationDecision) -> Void

    @Environment(\.colorScheme) private var scheme

    private var presentation: ApprovalCardPresentation {
        ApprovalCardPresentation.build(
            for: request,
            title: ConfirmationCenter.title(for: request),
            remaining: remaining
        )
    }

    var body: some View {
        let model = presentation
        ChatCardShell(.approval, grouping: grouping, identifier: "chat-approval-card-" + request.id) {
            ChatCardHeader(title: model.headerTitle, trailing: model.remainingLabel.map { .count($0) }) {
                DataSourceIcon(source: ConfirmationCenter.dataSource(for: request.tool))
            }
        } content: {
            model.hasContent ? contentSection(model) : nil
        } footer: {
            ChatCardActionBar(layout: .approval) {
                ChatCardActionButton(title: NSLocalizedString("批准一次", comment: ""), role: .primary,
                                     identifier: "chat-approval-once-" + request.id) { onResolve(.approved) }
                if ConfirmationCenter.allowsSessionApproval(for: request) {
                    ChatCardActionButton(title: NSLocalizedString("本次对话允许", comment: ""),
                                         identifier: "chat-approval-session-" + request.id) { onResolve(.approvedForSession) }
                }
                ChatCardActionButton(title: NSLocalizedString("拒绝", comment: ""),
                                     identifier: "chat-approval-reject-" + request.id) { onResolve(.rejected) }
            }
        }
    }

    private func contentSection(_ model: ApprovalCardPresentation) -> some View {
        ChatCardDetailList {
            if let externalBanner = model.externalBanner {
                Text(externalBanner)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let schedule = model.schedule {
                ChatCardScheduleRow(title: schedule.title, time: schedule.time, date: schedule.date,
                                    location: schedule.location, expanded: true)
            } else if let headline = model.headline, !headline.isEmpty {
                ChatCardDetailHeading(text: headline, lines: nil)
            }

            if let command = model.commandBlock, !command.isEmpty {
                Text(command)
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(ThemeColor.kText)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(model.rows) { row in
                rowView(row)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ApprovalCardRow) -> some View {
        switch row.kind {
        case let .diff(label, after, before):
            ChatCardDetailRow(label: label) {
                if case let .timeDate(afterTime, afterDate) = after,
                   case let .timeDate(beforeTime, beforeDate) = before {
                    alignedTimeDateDiff(
                        afterTime: afterTime, afterDate: afterDate,
                        beforeTime: beforeTime, beforeDate: beforeDate
                    )
                } else {
                    valueView(after, size: 15, weight: .medium, color: ThemeColor.kText, strikethrough: false)
                    valueView(before, size: 13.5, weight: .regular, color: ThemeColor.kTextSubtlest, strikethrough: true)
                }
            }

        case let .field(label, value):
            ChatCardDetailRow(label: label) {
                valueView(value, size: 14, weight: .medium, color: ThemeColor.kTextSubtle, strikethrough: false)
            }

        case let .notice(text):
            ChatCardDetailText(text: text)
        }
    }

    @ViewBuilder
    private func valueView(
        _ value: ApprovalDisplayValue,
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
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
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
